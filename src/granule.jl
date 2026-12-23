import Downloads
import AWSS3
import Aria2_jll

# Custom downloader for Julia 1.6 which doensn't have NETRC + Cookie support
# This is a method because it will segfault if precompiled.
function custom_downloader()
    downloader = Downloads.Downloader()
    easy_hook =
        (easy, _) -> begin
            Downloads.Curl.setopt(easy, Downloads.Curl.CURLOPT_NETRC, Downloads.Curl.CURL_NETRC_OPTIONAL)
            Downloads.Curl.setopt(easy, Downloads.Curl.CURLOPT_COOKIEFILE, "")
        end
    downloader.easy_hook = easy_hook
    return downloader
end

function _download(kwargs...)
    downloader = custom_downloader()
    Downloads.download(kwargs...; downloader = downloader)
end

function _request(args...; kwargs...)
    downloader = custom_downloader()
    Downloads.request(args...; kwargs..., downloader = downloader)
end

function create_aws_config(daac = "nsidc", region = "us-west-2")
    expiry = DateTime(get(ENV, "AWS_SESSION_EXPIRES", typemin(DateTime)))
    if expiry < Dates.now(UTC)
        # If credentials are expired or unset, get new ones
        creds = get_s3_credentials(daac)
        set_env!(creds)
    else
        # Otherwise, get them from the environment
        creds = AWSS3.AWSCredentials(
            get(ENV, "AWS_ACCESS_KEY_ID", ""),
            get(ENV, "AWS_SECRET_ACCESS_KEY", ""),
            get(ENV, "AWS_SESSION_TOKEN", ""),
            expiry = DateTime(get(ENV, "AWS_SESSION_EXPIRES", typemax(DateTime))),
        )
    end

    AWSS3.global_aws_config(; creds, region)
end

function _s3_download(url, fn, config = create_aws_config())
    bucket, path = split(last(split(url, "//")), "/"; limit = 2)
    AWSS3.s3_get_file(config, bucket, path, fn)
end

"""
    Granule

One data file of a mission product, such as an ATL08 file of ICESat-2. A granule
has an `id` (the file name), a `url` (a local path or a download address), the
`info` from the file name, and the `polygons` of its footprint from
[`search`](@ref). The subtypes are [`ICESat_Granule`](@ref),
[`ICESat2_Granule`](@ref) and [`GEDI_Granule`](@ref).
"""
abstract type Granule end
Base.:(==)(a::Granule, b::Granule) = id(a) == id(b)
id(g::Granule) = g.id

Base.show(io::IO, g::Granule) = _show(io, g)
Base.show(io::IO, ::MIME"text/plain", g::Granule) = _show(io, g)
function _show(io, g::T) where {T<:Granule}
    print(io, "$T with id $(id(g))")
end

# Polygons as nested vectors: polygons, rings, points. `g.polygons` holds the
# `[lat, lon]` points of CMR; `footprint` returns `[lon, lat]` points.
const MultiPolygonType = Vector{Vector{Vector{Vector{Float64}}}}

"""
    footprint(g::Granule)

Return the footprint of granule `g` as a `GeoInterface.MultiPolygon` of
longitude and latitude (EPSG:4326), or `nothing` if `g` has no footprint.
Use the GeoInterface functions on it, such as `GeoInterface.coordinates` and
`GeoInterface.extent`, or pass it to packages that accept GeoInterface
geometries, such as GeometryOps.

For a granule from [`search`](@ref), this is the footprint from NASA CMR, which
`g.polygons` stores as nested vectors in the `[lat, lon]` order of CMR. For a
local granule from [`granule`](@ref) or
[`granules`](@ref), `g.polygons` is empty, and the footprint is read from the
file. ICESat-2 files store it in `orbit_info`. GEDI and ICESat files have no
footprint, so their bounding box (`GeoInterface.extent(g)`) is returned as a
polygon instead, with a warning (once per session). A granule without
polygons and without a local file returns `nothing`.

The footprint is a coarse outline of the area the granule covers, not the
exact ground track: a granule whose footprint overlaps an area can still have
no data in it. Use [`InExtent`](@ref) on the table of the granule for the exact
selection. CMR connects the points of the footprint with great-circle arcs,
while GeoInterface packages connect them with straight lines in longitude and
latitude, so for long edges the two outlines differ.

!!! warning

    For a local granule, this opens the .h5 file.
"""
function footprint(g::Granule)
    isempty(g.polygons) || return _cmr_footprint(g.polygons)
    isfile(g.url) || return nothing
    return _extent_footprint(g)
end

# `[lon, lat]` points as a GeoInterface multipolygon.
_multipolygon(polygons::MultiPolygonType) = GeoInterface.MultiPolygon(polygons; crs = GeoFormatTypes.EPSG(4326))

# The CMR polygons of `g.polygons`, which have `[lat, lon]` points.
_cmr_footprint(polygons::MultiPolygonType) =
    _multipolygon([[[[lon, lat] for (lat, lon) in ring] for ring in polygon] for polygon in polygons])

# The bounding box of a granule as its footprint, for files without a footprint.
function _extent_footprint(g::Granule)
    @warn "The file of $(id(g)) has no footprint, so `footprint` returns its bounding box. " *
          "Other granules without a footprint are not reported." maxlog = 1
    ext = GeoInterface.extent(g)
    (xmin, xmax), (ymin, ymax) = Float64.(ext.X), Float64.(ext.Y)
    ring = [[xmin, ymin], [xmax, ymin], [xmax, ymax], [xmin, ymax], [xmin, ymin]]
    return _multipolygon([[ring]])
end

function HDF5.h5open(granule::Granule)
    HDF5.h5open(granule.url, "r")
end

"""
    download!(granule::Granule, folder=".")

Download the file associated with `granule` to the `folder`, from an http(s) location
if it doesn't already exists locally.

Will require credentials (netrc) which can be set with [`netrc!`](@ref).
"""
function download!(granule::Granule, folder = ".")
    # Normalize and ensure the directory exists
    folder = normpath(abspath(folder))
    mkpath(folder)

    fn = joinpath(folder, id(granule))
    if isfile(fn)
        granule.url = fn
        return granule
    end
    isfile(granule.url) && return granule
    tmp = tempname(folder)
    if startswith(granule.url, "http")
        _download(granule.url, tmp)
    elseif startswith(granule.url, "s3")
        _s3_download(granule.url, tmp)
    else
        error("Can't determine how to download $(granule.url)")
    end
    mv(tmp, fn)
    granule.url = fn
    granule
end

"""
    download(granule::Granule, folder=".")

Download the file associated with `granule` to the `folder`, from an http(s) location
if it doesn't already exists locally. Returns a new granule. See [`download!`](@ref) for
a mutating version.

Will require credentials (netrc) which can be set with [`netrc!`](@ref).
"""
function download(granule::Granule, folder = ".")
    g = copy(granule)
    download!(g, folder)
end

"""
    rm(granule::Granule)

Remove the file associated with `granule` from the local filesystem.
"""
function Base.rm(granule::Granule)
    if isfile(granule.url)
        Base.rm(granule.url)
    else
        @warn("Can't delete $(granule.url)..")
    end
end

"""
    download!(granules::Vector{<:Granule}, folder=".")

Like [`download!`](@ref), but for a vector of `granules`.
Will make use of aria2c (parallel).
"""
function download!(granules::Vector{<:Granule}, folder::AbstractString = ".")
    # Normalize and ensure the directory exists
    folder = normpath(abspath(folder))
    mkpath(folder)

    # Download serially if s3 links are present
    if any(g -> startswith(g.url, "s3"), granules)
        return map(g -> download!(g, folder), granules)
    end

    f = write_urls(granules)
    cmd = `$(Aria2_jll.aria2c()) -i $f -c -d $folder`
    local io
    try
        io = run(pipeline(cmd, stdout = stdout, stderr = stderr), wait = false)
        while process_running(io)
            sleep(1)
        end
    catch e
        kill(io)
        println()
        throw(e)
    end

    for granule in granules
        granule.url = joinpath(folder, id(granule))
    end
    granules
end

"""
    download(granules::Vector{<:Granule}, folder=".")

Like [`download`](@ref), but for a vector of `granules`.
"""
function download(granules::Vector{<:Granule}, folder::AbstractString = ".")

    # Download serially if s3 links are present
    if any(g -> startswith(g.url, "s3"), granules)
        return map(g -> download(g, folder), granules)
    else
        download!(copy.(granules), folder)
    end
end

function Base.filesize(granule::T) where {T<:Granule}
    filesize(granule.url)
end

Base.isequal(a::Granule, b::Granule) = id(a) == id(b)
Base.hash(g::Granule, h::UInt) = hash(id(g), h)

"""
    sync(folder::AbstractString, all::Bool=false; kwargs...)
    sync(folders::AbstractVector{<:AbstractString}, all::Bool=false; kwargs...)
    sync(product::Symbol, folder::AbstractString, all::Bool=false; kwargs...)
    sync(product::Symbol, folders::AbstractVector{<:AbstractString}, all::Bool=false; kwargs...)

Syncronize an existing archive of local granules in `folder(s)` with the latest granules available.
Specifically, this will run [`search`](@ref) and [`download`](@ref) for any granules not yet
present in folder(s), to the *first* folder in the list.

!!! warning

    Using sync could result in downloading significant (TB+) amounts of data.

Assumes all folders contain granules of the same product. If not, pass the
product as Symbol: [`sync`](@ref) instead.

When `all` is false (the default), sync will search only for granules past the date of
the latest granule found in `folders`. If true, it will search for all granules.
Note that ICESat granules are not timestamped, so sync will try to download
*all* ICESat granules not yet present, regardless of this setting.

Any `kwargs...` are passed to the [`search`](@ref) function. This enables
sync to only download granules within a certain extent, for example.
"""
function sync(folders::AbstractVector{<:AbstractString}, all::Bool = false; kwargs...)
    grans = reduce(vcat, granules.(folders))
    _sync!(grans, first(folders), all; kwargs...)
end
sync(folder::AbstractString, all::Bool = false; kwargs...) = sync([folder], all; kwargs...)

function sync(product::Symbol, folders::AbstractVector{<:AbstractString}, all::Bool = false; kwargs...)
    grans = reduce(vcat, granules.(folders))
    filter!(g -> sproduct(g) == product, grans)
    _sync!(grans, first(folders), all; kwargs...)
end
sync(product::Symbol, folder::AbstractString, all::Bool = false; kwargs...) = sync(product, [folder], all; kwargs...)

function _sync!(granules, folder, all; kwargs...)
    isempty(granules) && error("No granules found in provided folder(s).")
    g = first(granules)
    ngranules = if length(granules) == 0 || !haskey(info(granules[end]), :date) || all
        Set(search(mission(g), sproduct(g); kwargs...))
    else
        sort!(granules, by = x -> id(x))
        Set(search(mission(g), sproduct(g); after = info(granules[end]).date, kwargs...))
    end
    setdiff!(ngranules, Set(granules))
    download!(collect(ngranules), folder)
end
