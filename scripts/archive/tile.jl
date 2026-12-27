#!/usr/bin/env julia
#=
Tile ICESat-2 ATL08 (v007) and GEDI L2A (v003) granules into 1x1 degree folders,
using the archive format of `archive_atl08.jl` and `archive_gedi.jl`.

    julia --project=. tile.jl search <product> [--extent=minx,miny,maxx,maxy]
    julia --project=. tile.jl run <product> [--workers=4] [--threads=1] [--batch=16] [--downloads=16] [--requests=128]
    julia --project=. tile.jl status <product>
    julia --project=. tile.jl one <granule.h5>...

Use the pixi tasks instead, see README.md. `<product>` is ATL08 or GEDI02_A. Files:

    $ARCHIVE_DIR/<product>/granules.gpkg              search result: id, url and CMR footprint, cut at the antimeridian
    $ARCHIVE_DIR/<product>/done.txt                   tiled granules, one line each
    $ARCHIVE_DIR/<product>/errors.txt                 failed granules, tried again in the next run
    $ARCHIVE_DIR/<product>/log.txt                    warnings of `run`, also of its workers
    $ARCHIVE_DIR/<product>/N52E004/<granule>.parquet  one file per tile the granule crosses
    $DOWNLOAD_DIR/<product>/<granule>.h5              downloads, removed once tiled

A granule writes a file to every 1x1 degree tile its footprint intersects, and to every
tile with points. Tiles without points get a valid Parquet file with zero rows, so each
tile folder shows which granules were checked. Tiles are named after their lower-left
corner, like Copernicus DEM: N52E004 covers longitude 4 to 5 and latitude 52 to 53.

`run` fetches granules while the workers tile those that are there. Only the needed parts of
a granule are fetched (see range_read.jl); if that fails, the whole file is downloaded with
aria2c. Only this (master) process writes done.txt and errors.txt, and a pidfile lock allows one `run` per
product, so ATL08 and GEDI02_A can run at the same time.
=#

using Dates, Distributed, Logging, Printf
using DataFrames, DBInterface, DuckDB, JSON
using Base.Filesystem: JL_O_APPEND, JL_O_CREAT, JL_O_RDWR, JL_O_TRUNC, JL_O_WRONLY
using FileWatching.Pidfile: mkpidlock
using GeoFormatTypes: EPSG
import GeoDataFrames
import GeoInterface as GI
import GeometryOps as GO
using ProgressMeter: Progress, next!
using SpaceAltimetry

module ATL08Archive
include("archive_atl08.jl")
end

module GEDIArchive
include("archive_gedi.jl")
end

const TEST_DATA = normpath(joinpath(@__DIR__, "..", "..", "test", "data"))
const PRODUCTS = Dict(
    "ATL08" => (;
        mission = :ICESat2, version = 7, archive = ATL08Archive, build = ATL08Archive.build_atl08,
        template = "ATL08_20201121151145_08920913_007_01.h5",
    ),
    "GEDI02_A" => (;
        mission = :GEDI, version = 3, archive = GEDIArchive, build = GEDIArchive.build_gedi,
        template = "GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003.h5",
    ),
)

function product_of(id::AbstractString)
    for p in keys(PRODUCTS)
        startswith(id, p * "_") && return p
    end
    error("Unknown product for $id, expected one of $(join(keys(PRODUCTS), ", "))")
end

function check_product(p)
    haskey(PRODUCTS, p) || error("Unknown product $p, expected one of $(join(keys(PRODUCTS), ", "))")
    return p
end

archive_dir(product) = joinpath(get(ENV, "ARCHIVE_DIR", joinpath(@__DIR__, "data", "archive")), product)
download_dir(product) = joinpath(get(ENV, "DOWNLOAD_DIR", joinpath(@__DIR__, "data", "download")), product)

# An error on one line. Showing an error can throw itself (see `TileError`): then only its type is given.
function oneline(e)
    msg = try
        sprint(showerror, e)
    catch
        "$(typeof(e)) (its message can't be shown)"
    end
    return replace(msg, r"\s*\n\s*" => " | ")
end

include("range_read.jl")

# ─── Tiles ────────────────────────────────────────────────────────────────────

"""Name of the 1x1 degree tile with lower-left corner `(x, y)`, like Copernicus DEM: N52E004."""
tile_name(x::Int, y::Int) = string(y < 0 ? 'S' : 'N', lpad(abs(y), 2, '0'), x < 0 ? 'W' : 'E', lpad(abs(x), 3, '0'))

"""Name of the tile that contains the point `(lon, lat)`."""
point_tile(lon::Real, lat::Real) = tile_name(clamp(floor(Int, lon), -180, 179), clamp(floor(Int, lat), -90, 89))

# Whether an edge of the footprint jumps over the antimeridian, like 179 to -179.
function crosses_antimeridian(footprint)
    for poly in GI.getgeom(footprint), ring in GI.getring(poly)
        prev = nothing
        for p in GI.getpoint(ring)
            x = GI.x(p)
            !isnothing(prev) && abs(x - prev) > 180 && return true
            prev = x
        end
    end
    return false
end

"""
    split_footprint(footprint) -> footprint

The footprint as it is written to granules.gpkg: cut at the antimeridian if it crosses
it. CMR gives such a footprint as one polygon whose longitudes jump from 179 to -179,
which is a polygon around the world for everything that takes it as planar (GDAL, QGIS,
an intersection with an `Extent`). The cut is made on the sphere, where the great-circle
edges cross the antimeridian. Other footprints are returned as they are.
"""
function split_footprint(footprint)
    (isnothing(footprint) || !crosses_antimeridian(footprint)) && return footprint
    try
        return GO.antimeridian_split(footprint)
    catch e
        @warn "Can't split the footprint at the antimeridian, keeping it as it is: $(oneline(e))"
        return footprint
    end
end

# The points that spherical `segmentize` adds on a meridian edge at the antimeridian, and
# the corners of that edge, can come out as +180 on the -180 side of a split footprint.
# Give each point at ±180 the sign of the nearest point of its ring that isn't at ±180.
function fix_antimeridian_sign(geom)
    polys = map(GI.getgeom(geom)) do poly
        map(GI.getring(poly)) do ring
            pts = [(Float64(GI.x(p)), Float64(GI.y(p))) for p in GI.getpoint(ring)]
            onseam = [abs(abs(x) - 180) < 1e-9 for (x, _) in pts]
            (any(onseam) && !all(onseam)) || return pts
            n = length(pts)
            for i in findall(onseam)
                for d in 1:n
                    a, b = mod1(i - d, n), mod1(i + d, n)
                    j = !onseam[a] ? a : !onseam[b] ? b : 0
                    j == 0 && continue
                    pts[i] = (copysign(180.0, pts[j][1]), pts[i][2])
                    break
                end
            end
            pts
        end
    end
    return GI.MultiPolygon(polys)
end

"""
    footprint_tiles(footprint; max_distance = 10_000) -> Set{String}

Names of the tiles that the footprint intersects. CMR footprints have great-circle
edges, so the edges are first densified along great circles (at most `max_distance`
meters apart), then cut at the antimeridian if that wasn't done yet (the footprints of
granules.gpkg are already cut, see [`split_footprint`](@ref)), and then intersected
with each tile. If that fails (e.g. a self-intersecting footprint), the tiles of the
densified outline are used. A granule without a footprint (`nothing`) has no footprint tiles.
"""
function footprint_tiles(footprint; max_distance = 10_000.0)
    isnothing(footprint) && return Set{String}()
    dense = GO.segmentize(GO.Spherical(), footprint; max_distance)
    try
        parts = crosses_antimeridian(footprint) ? GO.antimeridian_split(dense) : fix_antimeridian_sign(dense)
        return intersecting_tiles(parts)
    catch e
        @warn "Can't intersect the footprint with the tiles, using the tiles of its outline: $(oneline(e))"
        return Set(point_tile(GI.x(p), GI.y(p)) for p in GI.getpoint(dense))
    end
end

function intersecting_tiles(parts)
    tiles = Set{String}()
    for poly in GI.getgeom(parts)
        ext = GI.extent(poly)
        # Tiles whose interior overlaps the extent: a polygon ending at 5.0 doesn't reach tile 5.
        xs = clamp(floor(Int, ext.X[1]), -180, 179):clamp(ceil(Int, ext.X[2]) - 1, -180, 179)
        ys = clamp(floor(Int, ext.Y[1]), -90, 89):clamp(ceil(Int, ext.Y[2]) - 1, -90, 89)
        for x in xs, y in ys
            x0, y0 = Float64(x), Float64(y)
            cell = GI.Polygon([[(x0, y0), (x0 + 1, y0), (x0 + 1, y0 + 1), (x0, y0 + 1), (x0, y0)]])
            GO.intersects(cell, poly) && push!(tiles, tile_name(x, y))
        end
    end
    return tiles
end

"""Number of points and their bounding box per tile."""
function tile_stats(tiles::AbstractVector{String}, lon::AbstractVector, lat::AbstractVector)
    stats = Dict{String,Tuple{Int,Vector{Float64}}}()
    for (t, x, y) in zip(tiles, lon, lat)
        n, b = get!(() -> (0, [Inf, Inf, -Inf, -Inf]), stats, t)
        b[1] = min(b[1], x); b[2] = min(b[2], y); b[3] = max(b[3], x); b[4] = max(b[4], y)
        stats[t] = (n + 1, b)
    end
    return stats
end

# ─── Tiling one granule (runs on the workers) ─────────────────────────────────

# The output of `build` for granules without any data, which `table()` can't read:
# zero rows with the columns of the product's test granule.
const TEMPLATES = Dict{String,Any}()

function empty_build(product, path)
    p = PRODUCTS[product]
    t = get!(TEMPLATES, product) do
        b = p.build(joinpath(TEST_DATA, p.template))
        (; df = b.df[1:0, :], b.archive_meta, b.col_meta, b.out_cols)
    end
    g = granule(path)
    table_meta = Dict{String,Any}(string(k) => p.archive.jsonable(v) for (k, v) in pairs(SpaceAltimetry._info(g)))
    archive_meta = merge(t.archive_meta, Dict{String,Any}(
        "created_utc" => Dates.format(now(UTC), dateformat"yyyy-mm-ddTHH:MM:SS") * "Z",
        "nrow" => 0, "bbox" => nothing,
    ))
    return (; df = copy(t.df), table_meta, archive_meta, t.col_meta, t.out_cols)
end

# DuckDB writes no GeoParquet `geo` key for a file without rows, so add it ourselves.
const EMPTY_GEO = """{"version":"2.0.0","primary_column":"geometry","columns":{"geometry":{"encoding":"WKB","geometry_types":["Point"]}}}"""

"""
    write_tiles(outdir, stem, df, b, tiles, stats, archive)

Write `<outdir>/<tile>/<stem>.parquet` for each tile, with the rows of `df` whose `_tile`
is that tile (possibly none). The footer has the metadata of `b`, with the tile and its
number of points and bounding box. A tile without points only gets the granule metadata
and the tile: no column descriptions and no statistics, to keep these many files small.
Each file is written to `.tmp.<pid>` and then renamed, so processes never write to the
same temporary file.
"""
function write_tiles(outdir, stem, df, b, tiles, stats, archive; compression_level = 3)
    meta_json = JSON.json(b.table_meta)
    cols_json = JSON.json(b.col_meta)
    db = DuckDB.DB()
    # Query a `Connection`, not the `DB`: DBInterface.execute on a `DB` leaves the prepared
    # statement to the GC, and its finalizer can deadlock a later scan of a Julia table on
    # the same connection. DuckDB runs on the Julia threads, so `--threads` sets its parallelism.
    con = db.main_connection
    try
        DuckDB.register_data_frame(con, df, "granule")
        # Sorted on tile, so the per-tile queries only read the row groups of their tile.
        DBInterface.execute(con, """
            CREATE TEMP TABLE tiles AS
            SELECT ST_GeomFromWKB(_wkb)::GEOMETRY('OGC:CRS84') AS geometry, * EXCLUDE (_wkb, longitude, latitude)
            FROM granule ORDER BY _tile, $(archive.ORDER_BY)""")
        DuckDB.unregister_data_frame(con, "granule")
        for tile in tiles
            n, bbox = get(stats, tile, (0, nothing))
            kv = if n > 0
                archive_meta = merge(b.archive_meta, Dict{String,Any}("tile" => tile, "nrow" => n, "bbox" => bbox))
                Dict(
                    "spacealtimetry:metadata" => meta_json,
                    "spacealtimetry:archive" => JSON.json(archive_meta),
                    "spacealtimetry:columns" => cols_json,
                )
            else
                archive_meta = merge(b.archive_meta, Dict{String,Any}("tile" => tile))
                delete!(archive_meta, "nrow")
                delete!(archive_meta, "bbox")
                Dict(
                    "spacealtimetry:metadata" => meta_json,
                    "spacealtimetry:archive" => JSON.json(archive_meta),
                    "geo" => EMPTY_GEO,
                )
            end
            out = joinpath(outdir, tile, stem * ".parquet")
            tmp = out * ".tmp." * string(getpid())
            mkpath(dirname(out))
            DBInterface.execute(con, """
                COPY (SELECT * EXCLUDE (_tile) FROM tiles WHERE _tile = '$tile' ORDER BY $(archive.ORDER_BY))
                TO '$(replace(tmp, "'" => "''"))'
                (FORMAT PARQUET, PARQUET_VERSION V2, GEOPARQUET_VERSION 'V2',
                 COMPRESSION ZSTD, COMPRESSION_LEVEL $compression_level,
                 KV_METADATA $(archive.sql_kv_literal(kv)))""")
            mv(tmp, out; force = true)
        end
    finally
        DBInterface.close!(db)
    end
end

"""
    tile_granule(path, footprint, outdir) -> NamedTuple

Archive the granule at `path` into a file per tile under `outdir`, for the tiles that
its `footprint` intersects and the tiles of its points. Points outside the footprint
tiles are still written, and counted in `outside`.
"""
function tile_granule(path::AbstractString, footprint, outdir::AbstractString)
    t0 = time()
    id = basename(path)
    product = product_of(id)
    p = PRODUCTS[product]
    b = p.archive.has_data(path) ? p.build(path) : empty_build(product, path)
    df = SpaceAltimetry.materialize!(b.df)
    df[!, :_tile] = String[point_tile(x, y) for (x, y) in zip(df.longitude, df.latitude)]
    stats = tile_stats(df._tile, df.longitude, df.latitude)
    ftiles = footprint_tiles(footprint)
    outside = count(t -> !(t in ftiles), df._tile)
    tiles = sort!(collect(union(ftiles, keys(stats))))
    write_tiles(outdir, first(splitext(id)), df, b, tiles, stats, p.archive)
    return (; id, rows = nrow(df), ntiles = length(tiles), nempty = length(tiles) - length(stats), outside, seconds = time() - t0)
end

"""
An error on a worker, as text. The worker shows its own errors, as some can't be shown
in another process: an `HDF5.API.H5Error` refers to an error stack of libhdf5 in the
process that threw it, so showing it on the master throws ("not an error stack ID").
"""
struct TileError <: Exception
    msg::String
end
Base.showerror(io::IO, e::TileError) = print(io, e.msg)

# A worker that takes longer over a granule hangs.
const MAX_TILE_SECONDS = 1800

# The system kills this process after `seconds`, also if Julia hangs; 0 turns that off.
alarm(seconds) = ccall(:alarm, Cuint, (Cuint,), seconds)

# Returns the error instead of throwing it, so it arrives as is, not in a RemoteException.
function tile_job(job)
    alarm(MAX_TILE_SECONDS)
    try
        return tile_granule(job.path, job.footprint, job.outdir)
    catch e
        return TileError(oneline(e))
    finally
        alarm(0)
    end
end

# ─── Search, done and errors ──────────────────────────────────────────────────

granules_file(adir) = joinpath(adir, "granules.gpkg")

function parse_extent(s)
    x0, y0, x1, y1 = parse.(Float64, split(s, ','))
    return Extent(X = (x0, x1), Y = (y0, y1))
end

"""
Search CMR for all granules of `product` and write their id, url and footprint to granules.gpkg.
Footprints that cross the antimeridian are cut there, see [`split_footprint`](@ref).
Granules without a footprint in CMR are kept, with an empty geometry; they are tiled by their points only.
"""
function search_granules(product; extent = nothing)
    p = PRODUCTS[product]
    kw = isnothing(extent) ? (;) : (; extent)
    gs = search(p.mission, Symbol(product); version = p.version, kw...)
    fps = footprint.(gs)
    nofp = count(isnothing, fps)
    nofp > 0 && @warn "$nofp granules have no footprint in CMR, they are tiled by their points only"
    # MultiPolygons of the same type, also for the footprints that are cut at the antimeridian.
    geometry = [isnothing(f) ? missing : GO.tuples(split_footprint(f); crs = EPSG(4326)) for f in fps]
    df = DataFrame(id = SpaceAltimetry.id.(gs), url = [g.url for g in gs]; geometry)
    unique!(df, :id)
    adir = archive_dir(product)
    mkpath(adir)
    out = granules_file(adir)
    tmp = joinpath(adir, "granules.tmp.gpkg")
    isfile(tmp) && rm(tmp)
    GeoDataFrames.write(tmp, df; layer_name = "granules", crs = EPSG(4326))
    mv(tmp, out; force = true)
    done = read_done(adir)
    @info "$product: wrote $(nrow(df)) granules to $out, of which $(count(in(done), df.id)) are done"
end

"""Granules of granules.gpkg, with the footprints as plain coordinates, so they can be sent to workers."""
function read_granules(adir)
    fn = granules_file(adir)
    isfile(fn) || error("$fn doesn't exist, run `search` first")
    df = GeoDataFrames.read(fn)
    geom = first(GI.geometrycolumns(df))
    footprint = [ismissing(g) ? nothing : GO.tuples(g) for g in df[!, geom]]
    return DataFrame(id = df.id, url = df.url; footprint)
end

# The first field of each line is the granule id.
function read_ids(fn)
    isfile(fn) || return Set{String}()
    return Set(first(split(l, '\t')) for l in eachline(fn) if !isempty(l))
end
read_done(adir) = read_ids(joinpath(adir, "done.txt"))

# Send all log messages of this process to the end of `fn`, to keep them out of the progress
# bar. The file is unbuffered, so processes can share it.
log_to(fn) = global_logger(SimpleLogger(Base.Filesystem.open(fn, JL_O_WRONLY | JL_O_CREAT | JL_O_APPEND, 0o644)))

# A crash can leave a line without its newline: end it, so the next line isn't glued to it.
function end_last_line(fn)
    isfile(fn) && filesize(fn) > 0 || return
    last = open(io -> (seekend(io); skip(io, -1); read(io, UInt8)), fn)
    last == UInt8('\n') || open(io -> write(io, '\n'), fn, "a")
    return
end

# ─── Downloading and the run loop (master) ────────────────────────────────────

complete(path) = isfile(path) && !isfile(path * ".aria2")

# Whether Julia is exiting, e.g. on Ctrl-C or SIGTERM.
const EXITING = Ref(false)

# The running aria2c, so it can be stopped when Julia exits.
const ARIA2C = Ref{Union{Nothing,Base.Process}}(nothing)
stop_aria2c() = (p = ARIA2C[]; !isnothing(p) && process_running(p) && kill(p); nothing)

# aria2c of the system (or of pixi/conda) if there is one, else the one of Aria2_jll. The
# latter can't start with Julia 1.13: it loads the OpenSSL of Julia, which has no legacy
# provider ("OSSL_PROVIDER_load 'legacy' failed").
function aria2c_cmd()
    exe = Sys.which("aria2c")
    return isnothing(exe) ? SpaceAltimetry.Aria2_jll.aria2c() : Cmd([exe])
end

"""Download the granules of `jobs` that aren't complete yet with aria2c; return the jobs whose file is complete."""
function download_batch(jobs, ddir; downloads = 8)
    need = filter(j -> !complete(j.path), jobs)
    if !isempty(need)
        list = joinpath(ddir, "aria2c-$(getpid()).txt")
        write(list, join((j.url for j in need), '\n') * '\n')
        cmd = `$(aria2c_cmd()) --input-file=$list --dir=$ddir --max-concurrent-downloads=$downloads
            --continue=true --auto-file-renaming=false --allow-overwrite=true
            --console-log-level=error --summary-interval=0 --download-result=hide --show-console-readout=false`
        # Not to the terminal: aria2c keeps clearing the current line there.
        out = list * ".log"
        open(out, "w") do io
            ARIA2C[] = Base.run(pipeline(ignorestatus(cmd); stdout = io, stderr = io); wait = false)
            wait(ARIA2C[])
        end
        # Signed urls hold a signature and the user name: never show the query.
        said = replace(strip(read(out, String)), r"\?\S*" => "")
        rm(out)
        code = ARIA2C[].exitcode
        ARIA2C[] = nothing
        rm(list; force = true)
        # Nothing downloaded at all is not a problem of single granules (aria2c can't start,
        # no login, server down): stop, instead of going through all batches without downloads.
        any(j -> complete(j.path), need) || error(
            "None of the $(length(need)) downloads succeeded (aria2c exit code $code). " *
            "Check the Earthdata login in ~/.netrc and try one url by hand: aria2c $(first(need).url)\n$said")
    end
    ready = filter(j -> complete(j.path), jobs)
    nfail = length(jobs) - length(ready)
    nfail > 0 && @warn "$nfail of $(length(jobs)) downloads failed, they are tried again in the next run"
    return ready
end

# DuckDB.jl runs DuckDB on the Julia threads, so `threads` is also the DuckDB parallelism per worker.
# Their log messages go to the file `log`.
function start_workers(n, threads, log)
    flags = ["--project=$(Base.active_project())", "--threads=$threads", "--heap-size-hint=4G"]
    # Connecting to a new worker failed once (ECONNREFUSED) and worked when tried again.
    ws = retry(() -> addprocs(n; exeflags = flags); delays = ExponentialBackOff(n = 3, first_delay = 5.0))()
    Distributed.remotecall_eval(Main, ws, :(include($(@__FILE__))))
    Distributed.remotecall_eval(Main, ws, :(log_to($log); nothing))
    return ws
end

alive(w) = try
    remotecall_fetch(myid, w) == w
catch
    false
end

"""
Fetch the granule of `job` to `job.path`: only the needed parts, or the whole file if that
fails. One whole file is downloaded at a time; those that wait for that give up when `stopped()`.
"""
function fetch_job(job, client, whole_lock, stopped)
    complete(job.path) && return    # left by a previous run
    try
        fetch_granule(client, job.url, job.path)
        return
    catch e
        @warn "$(basename(job.path)): range reads failed, downloading the whole file: $(oneline(e))"
        rm(job.path * ".part"; force = true)
    end
    lock(whole_lock) do
        stopped() && error("the run is stopping")
        isempty(download_batch([job], dirname(job.path); downloads = 1)) && error("download failed")
    end
    return
end

# Stop after this many failed granules in a row: the network, login or a disk has a problem then.
const MAX_FAILED = 10

"""
    process_jobs(record, jobs, ws, client; new_worker, batch, downloads)

Fetch `jobs`, `downloads` at a time, and tile them on the workers `ws`, one job per worker
at a time. At most `batch` fetched granules wait for a worker. `record(job, result)` is
called for each job, with the result of `tile_granule` or an exception; if it throws, the run
stops. A worker that dies (e.g. out of memory, or after `MAX_TILE_SECONDS`) fails only its
own job, and is replaced in `ws` by `new_worker()`.
"""
function process_jobs(record, jobs, ws, client; new_worker, batch, downloads)
    queue = Channel{Any}(length(jobs))
    foreach(j -> put!(queue, j), jobs)
    close(queue)
    ready = Channel{Any}(batch)
    whole_lock = ReentrantLock()
    failure = Ref{Any}(nothing)    # what stopped the run, if anything
    stopped() = !isnothing(failure[]) || EXITING[]
    # An error in any task stops all others: fetching ends, and workers finish the granule they are at.
    function stop(e)
        isnothing(failure[]) && (failure[] = e)
        close(ready)
    end
    function fetcher()
        for job in queue
            stopped() && break
            try
                fetch_job(job, client, whole_lock, stopped)
            catch e
                stopped() && break    # not a problem of this granule
                record(job, e)
                continue
            end
            stopped() && break
            put!(ready, job)
        end
    end
    function tiler(k)
        for job in ready
            stopped() && break
            r = try
                remotecall_fetch(tile_job, ws[k], job)
            catch e
                e
            end
            # When Julia exits, it stops the workers: don't start new ones, they would stay.
            EXITING[] && break
            if r isa Exception && !alive(ws[k])
                @warn "Worker $(ws[k]) died on $(basename(job.path)), starting a new one"
                ws[k] = new_worker()
            end
            record(job, r)
        end
    end
    guarded(f) = try
        f()
    catch e
        stop(e)
    end
    @sync begin
        for k in eachindex(ws)
            @async guarded(() -> tiler(k))
        end
        @async begin
            @sync for _ in 1:downloads
                @async guarded(fetcher)
            end
            close(ready)    # the tilers finish what is still in there
        end
    end
    isnothing(failure[]) || throw(failure[])
    return
end

"""Tile all granules of granules.gpkg that are not in done.txt."""
function run_tiling(product; workers = 4, threads = 1, batch = 16, downloads = 16, requests = 128)
    adir, ddir = archive_dir(product), download_dir(product)
    mkpath(adir)
    mkpath(ddir)
    # The lock is refreshed while running; a lock left by a killed run is removed after a minute.
    lock = try
        mkpidlock(joinpath(adir, "run.pid"); wait = false, stale_age = 60)
    catch e
        error("Another `run` of $product is busy, or was killed less than a minute ago (lock $(joinpath(adir, "run.pid"))): $(oneline(e))")
    end
    ws = Int[]
    try
        granules = read_granules(adir)
        done = read_done(adir)
        # Downloads left by a run that stopped between writing done.txt and removing them,
        # and range reads that were not complete.
        for f in readdir(ddir; join = true)
            (basename(f) in done || endswith(f, ".h5.part")) && rm(f)
        end
        todo = granules[.!in.(granules.id, Ref(done)), :]
        @info "$product: $(nrow(granules)) granules, $(length(done)) done, $(nrow(todo)) to do; archive $adir, downloads $ddir"
        nrow(todo) == 0 && return
        # Those that failed before go last, so they can't stop each new run at its start.
        sort!(todo, :id; by = in(read_ids(joinpath(adir, "errors.txt"))), alg = MergeSort)
        jobs = [(; path = joinpath(ddir, r.id), r.url, r.footprint, outdir = adir) for r in eachrow(todo)]
        logfile = joinpath(adir, "log.txt")
        append!(ws, start_workers(workers, threads, logfile))
        log_to(logfile)
        # Julia exits on Ctrl-C/SIGTERM without running `finally`. The last `atexit` runs first,
        # so this has to come after that of Distributed, which stops the workers.
        atexit(() -> (EXITING[] = true; stop_aria2c()))
        client = Client(; requests)

        foreach(end_last_line, (joinpath(adir, "done.txt"), joinpath(adir, "errors.txt")))
        donef = open(joinpath(adir, "done.txt"), "a")
        errf = open(joinpath(adir, "errors.txt"), "a")
        ndone = nerr = nfiles = nrows = failed_in_a_row = 0
        # One line per minute if the output is not a terminal.
        bar = Progress(length(jobs) + length(done); start = length(done), desc = "$product ", dt = stderr isa Base.TTY ? 1 : 60)
        function record(job, r)
            stamp = Dates.format(now(), "yyyy-mm-ddTHH:MM:SS")
            id = basename(job.path)
            if r isa Exception
                nerr += 1
                failed_in_a_row += 1
                msg = oneline(r)
                write(errf, join((id, stamp, msg), '\t') * "\n")
                flush(errf)
                # Fetched again in the next run; a partial download of aria2c is continued then.
                complete(job.path) && rm(job.path)
            else
                # One write per line, flushed, before the download is removed.
                write(donef, join((r.id, r.rows, r.ntiles, r.nempty, r.outside, @sprintf("%.1f", r.seconds), stamp), '\t') * "\n")
                flush(donef)
                rm(job.path; force = true)
                r.outside > 0 && @warn "$(r.id): $(r.outside) points outside the footprint tiles"
                ndone += 1
                nfiles += r.ntiles
                nrows += r.rows
                failed_in_a_row = 0
            end
            next!(bar; desc = "$product ($nerr errors) ")
            failed_in_a_row >= MAX_FAILED && error("The last $failed_in_a_row granules failed: check the network, " *
                "the Earthdata login in ~/.netrc and the disks. Last error: $(oneline(r))")
        end
        try
            process_jobs(record, jobs, ws, client; batch, downloads,
                new_worker = () -> only(start_workers(1, threads, logfile)))
        finally
            @printf(stderr, "\n%s: %d done, %d errors, %d tile files, %.1fM points, %.1f GB fetched with range reads\n",
                product, ndone, nerr, nfiles, nrows / 1e6, client.nbytes[] / 1e9)
            close(donef)
            close(errf)
        end
    finally
        stop_aria2c()
        close(lock)
        rmprocs(filter(in(Distributed.workers()), ws))
    end
end

function status(product)
    adir, ddir = archive_dir(product), download_dir(product)
    fn = granules_file(adir)
    ids = isfile(fn) ? GeoDataFrames.read(fn).id : String[]
    done = read_done(adir)
    failed = setdiff(read_ids(joinpath(adir, "errors.txt")), done)
    downloads = isdir(ddir) ? count(f -> endswith(f, ".h5") && complete(joinpath(ddir, f)), readdir(ddir)) : 0
    println("$product: $(length(ids)) granules in $fn")
    println("  done: $(count(in(done), ids)), to do: $(count(!in(done), ids))")
    println("  failed (not done yet): $(length(failed)), see $(joinpath(adir, "errors.txt"))")
    println("  complete downloads waiting: $downloads in $ddir")
end

"""
Tile local files, for testing. The footprint comes from granules.gpkg, or else from CMR
(GEDI files have no footprint, only a bounding box, which would give many empty tiles).
"""
function tile_files(paths)
    for path in paths
        product = product_of(basename(path))
        adir = archive_dir(product)
        fn = granules_file(adir)
        g = isfile(fn) ? read_granules(adir) : nothing
        i = isnothing(g) ? nothing : findfirst(==(basename(path)), g.id)
        fp = isnothing(i) ? footprint(search(granule(path))) : g.footprint[i]
        r = tile_granule(path, fp, adir)
        @info @sprintf("%s: %d points in %d tiles (%d without points, %d points outside the footprint tiles) in %s [%.1f s]",
            r.id, r.rows, r.ntiles, r.nempty, r.outside, adir, r.seconds)
    end
end

# ─── Command line ─────────────────────────────────────────────────────────────

function options(args)
    opts = Dict{String,String}()
    for a in args
        startswith(a, "--") && occursin('=', a) || error("Expected --key=value, got $a")
        k, v = split(a[3:end], '='; limit = 2)
        opts[k] = v
    end
    return opts
end

function main(args)
    usage = "usage: tile.jl search|run|status <product> [--key=value...] or tile.jl one <granule.h5>..."
    length(args) >= 2 || (println(usage); return)
    cmd = args[1]
    if cmd == "one"
        tile_files(args[2:end])
        return
    end
    product = check_product(args[2])
    opts = options(args[3:end])
    if cmd == "search"
        extent = haskey(opts, "extent") ? parse_extent(opts["extent"]) : nothing
        search_granules(product; extent)
    elseif cmd == "run"
        run_tiling(product;
            workers = parse(Int, get(opts, "workers", "4")),
            threads = parse(Int, get(opts, "threads", "1")),
            batch = parse(Int, get(opts, "batch", "16")),
            downloads = parse(Int, get(opts, "downloads", "16")),
            requests = parse(Int, get(opts, "requests", "128")))
    elseif cmd == "status"
        status(product)
    else
        println(usage)
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
