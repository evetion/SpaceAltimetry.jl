#!/usr/bin/env julia
#=
Archive an ICESat-2 ATL08 (v007) granule to GeoParquet 2.0 / Parquet V2 (ZSTD)
using SpaceAltimetry's `table()` API, WellKnownGeometry.jl, and DuckDB.jl.

Canonical archive format:
- Pure native-sensor archive: NO external raster sampling (WorldCover / COP-DEM)
  and NO aggressive quality filtering at export time, so raw .h5 granules can be
  safely deleted after archiving while keeping full flexibility downstream.
- 20 m sub-segment resolution (`longitude_20m`, `latitude_20m`, `h_te_best_fit_20m`,
  `h_canopy_20m`); SpaceAltimetry's `H5Table` automatically aligns and repeats
  all 100 m segment columns (inner = 5) to match the 20 m grid.
- Stores coordinates once as a native Parquet 2.11 `GeometryType(OGC:CRS84)` /
  GeoParquet 2.0 `geometry` column (2D WKB Point via `WellKnownGeometry.getwkb`),
  dropping raw `longitude`/`latitude` columns to avoid duplicating coordinates.
- Stores `height` as the single absolute elevation in **EGM2008 (EPSG:3855)** via
  `SpaceAltimetry.to_egm2008!`. Every other elevation (`dem_h_diff`,
  `h_te_median_diff`, `h_te_min_diff`, `h_canopy_20m`, `h_canopy`,
  `h_median_canopy`) is stored **relative to `height`**, so vertical datum
  cancels out across all auxiliary elevation columns.
- Embeds full provenance in Parquet footer `KV_METADATA`:
    * `spacealtimetry:metadata` — full `DataAPI.metadata(table(g))` (granule info + HDF5 file attrs)
    * `spacealtimetry:archive`  — package version, CRS, height conversion, row filter, bbox, nrow
    * `spacealtimetry:columns`  — per-column HDF5 source path, units, long_name, and transform/formula
- Atomic write (`<out>.tmp.<pid>` -> `<out>`), safe for parallel per-granule archiving.
- Writes a 0-byte marker file if no valid rows survive.

Usage:
    julia --project=scripts/archive scripts/archive/archive_atl08.jl [granule.h5] [out.parquet]

Defaults (when called with no arguments):
    granule = test/data/ATL08_20201121151145_08920913_007_01.h5
    out     = scripts/archive/ATL08_20201121151145_08920913_007_01.parquet
=#

using Dates
using DataFrames
using DBInterface
using DuckDB
using GeoFormatTypes
using GeoInterface
using JSON
using SpaceAltimetry
using SpaceAltimetry.H5Tables: Attribute, InvertBool, ToBool, ToDateTime, Variable
using Tables
using WellKnownGeometry

const REPO_ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const DEFAULT_GRANULE = joinpath(REPO_ROOT, "test", "data", "ATL08_20201121151145_08920913_007_01.h5")

"""
    atl08_archive_variables() -> Vector{Variable}

All native ATL08 v007 variables to keep in the permanent archive.
Placing the 2D 20 m variables first tells `SpaceAltimetry.table()` to run full
dimension resolution so 100 m 1D variables are automatically repeated ×5 to match
each 20 m sub-segment.
"""
function atl08_archive_variables()
    return Variable[
        # ── 20 m sub-segment coordinates, ground & canopy heights ──────────────
        # Center coordinates of each 20 m sub-segment (5 per 100 m segment); packed into WKB `geometry` and dropped.
        Variable(:longitude, "land_segments/longitude_20m", Float32),
        Variable(:latitude, "land_segments/latitude_20m", Float32),
        # Primary 20 m bare-earth elevation (m, converted to EGM2008 / EPSG:3855).
        Variable(:height, "land_segments/terrain/h_te_best_fit_20m", Float32),
        # Per-20 m terrain validity flag (valid ground photons present in this 20 m bin).
        Variable(:subset_te_flag, "land_segments/terrain/subset_te_flag", Int8),
        # 20 m RH98 canopy height above ATL08 ground; avoids ever re-scanning raw .h5 for canopy checks.
        Variable(:h_canopy_20m, "land_segments/canopy/h_canopy_20m", Float32),
        # Per-20 m canopy validity flag.
        Variable(:subset_can_flag, "land_segments/canopy/subset_can_flag", Int8),

        # ── Timing, along-track ID & ATL08 reference DEM (100 m segment) ─────
        # Exact UTC acquisition time (seasonality, glacier epoch, flood-pass timing).
        Variable(:datetime, "land_segments/delta_time", Float64,
                 ToDateTime("/ancillary_data/atlas_sdp_gps_epoch", SpaceAltimetry.gps_offset)),
        # Starting 20 m geosegment ID along-track (exact ordering, gap checks, ATL03 join key).
        Variable(:segment_id_beg, "land_segments/segment_id_beg", Int32),
        # ATL08's own reference DEM height (stored as `dem_h_diff = dem_h - height` below so it is
        # datum-independent and compresses well; used for gross-outlier sanity checks).
        Variable(:_dem_h, "land_segments/dem_h", Float32),
        # Source of dem_h (none, arctic, global, mss, antarctic).
        Variable(:dem_flag, "land_segments/dem_flag", Int8),

        # ── Terrain quality, uncertainty & photon distribution (100 m) ───────
        # 100 m terrain quality flag (true = good; preserved alongside 20 m subset_te_flag).
        Variable(:quality, "land_segments/terrain_flg", UInt8, InvertBool()),
        # NEW in v007: NASA composite terrain quality score (0-100) for ground reliability filtering.
        Variable(:te_quality_score, "land_segments/terrain/te_quality_score", Int8),
        # NEW in v007: NASA composite canopy quality score (0-100).
        Variable(:can_quality_score, "land_segments/canopy/can_quality_score", Int8),
        # Total vertical uncertainty of the terrain estimate (m).
        Variable(:height_error, "land_segments/terrain/h_te_uncertainty", Float32),
        # Slope/topography-driven component of terrain uncertainty (m).
        Variable(:sigma_topo, "land_segments/sigma_topo", Float32),
        # Vertical SD of classified terrain photons; separates flat open/water (<0.1 m) from rough canopy/roofs.
        Variable(:h_te_std, "land_segments/terrain/h_te_std", Float32),
        # Vertical skewness of classified terrain photons; flags positive canopy-tail contamination.
        Variable(:h_te_skew, "land_segments/terrain/h_te_skew", Float32),
        # 100 m median & minimum terrain photon heights (stored as deltas vs `height` below to compress well
        # and flag polynomial overshoot in h_te_best_fit_20m on steep ridges/canopy edges).
        Variable(:_h_te_median, "land_segments/terrain/h_te_median", Float32),
        Variable(:_h_te_min, "land_segments/terrain/h_te_min", Float32),
        # ATL08's own along-track ground slope from classified terrain photons (independent of COP-DEM).
        Variable(:terrain_slope, "land_segments/terrain/terrain_slope", Float32),

        # ── Water / specular detection, photon counts & atmosphere (100 m) ───
        # Total photons (noise + canopy + ground) in the 100 m segment (legacy `nphotons`).
        Variable(:n_seg_ph, "land_segments/n_seg_ph", Int32),
        # Classified GROUND photons only; far more diagnostic than n_seg_ph under dense tropical/mountain forest.
        Variable(:n_te_photons, "land_segments/terrain/n_te_photons", Int32),
        # Ground photons per laser shot; spikes strongly on specular/flooded water even below PMT saturation.
        Variable(:photon_rate_te, "land_segments/terrain/photon_rate_te", Float32),
        # Signal-to-noise ratio of the segment.
        Variable(:sensitivity, "land_segments/snr", Float32),
        # Apparent surface reflectance (ASR); spikes on smooth specular water, drops on dark wind-ruffled water.
        Variable(:reflectance, "land_segments/asr", Float32),
        # Detector saturation flag from ATL03 full_sat_fract (strong open-water indicator).
        Variable(:saturated, "land_segments/sat_flag", Int8),
        # Bright-surface flag (snow / specular returns).
        Variable(:brightness_flag, "land_segments/brightness_flag", UInt8),
        # Point spread function flag (above_threshold when sigma_atlas_land > 1 m).
        Variable(:psf_flag, "land_segments/psf_flag", UInt8),
        # True when >50% of photons were removed during ATL08 filtering.
        Variable(:phr, "land_segments/ph_removal_flag", UInt8, ToBool()),
        # True when clouds or blowing snow are likely present (layer_flag).
        Variable(:clouds, "land_segments/layer_flag", Int8, ToBool()),
        # Multiple scattering warning flag (no_layers = clear).
        Variable(:scattered, "land_segments/msw_flag", Int8),
        # Nighttime flag (much lower solar background noise; v007 expanded clear-night canopy handling).
        Variable(:night_flag, "land_segments/night_flag", UInt8, ToBool()),
        # Sun elevation angle (deg) for daytime background-noise weighting.
        Variable(:solar_elevation, "land_segments/solar_elevation", Float32),

        # ── Canopy structure & native surface flags (100 m segment) ──────────
        # 100 m RH98 & median canopy heights (valid even when 20 m canopy bins are sparse).
        Variable(:h_canopy, "land_segments/canopy/h_canopy", Float32),
        Variable(:h_median_canopy, "land_segments/canopy/h_median_canopy", Float32),
        # Vertical SD of canopy photons (canopy closure/roughness).
        Variable(:canopy_openness, "land_segments/canopy/canopy_openness", Float32),
        # Canopy & top-of-canopy photon counts (n_te / (n_te + n_ca) = ground penetration fraction).
        Variable(:n_ca_photons, "land_segments/canopy/n_ca_photons", Int32),
        Variable(:n_toc_photons, "land_segments/canopy/n_toc_photons", Int32),
        # Daily NOAA IMS snow/ice cover (snow_free_land / snow / ice); replaces crude winter calendar cutoffs.
        Variable(:segment_snowcover, "land_segments/segment_snowcover", UInt8),
        # Native static 250 m inland water mask (ANC33).
        Variable(:segment_watermask, "land_segments/segment_watermask", UInt8),
        # Native 100 m Copernicus CGLS-LC100 class (records what ATL08 saw, without external WorldCover sampling).
        Variable(:segment_landcover, "land_segments/segment_landcover", UInt8),
        # Native urban flag.
        Variable(:urban_flag, "land_segments/urban_flag", UInt8),
    ]
end

"""
    atl08_archive_attributes() -> Vector{Attribute}

Per-track constant attributes attached as columns.
"""
function atl08_archive_attributes()
    return Attribute[
        # Ground-track identifier ("gt1l".."gt3r") for track-pure rasterization and track-wise splits.
        Attribute(:track, "groundtrack_id"),
        # Strong vs weak ATLAS beam (strong beams penetrate dense canopy far better).
        Attribute(:strong_beam, "atlas_beam_type", x -> x == "strong"),
        # ATLAS spot number (1-6) for instrument/detector diagnostics.
        Attribute(:detector_id, "atlas_spot_number", x -> parse(Int8, x)),
    ]
end

function jsonable(x)
    x isa Symbol && return string(x)
    x isa Dates.TimeType && return string(x)
    x isa AbstractVector && return [jsonable(v) for v in x]
    x isa AbstractFloat && !isfinite(x) && return nothing
    return x
end

function extract_table_metadata(t, g)
    ks = metadatakeys(t)
    if isempty(ks)
        return Dict{String,Any}(string(k) => jsonable(v) for (k, v) in pairs(SpaceAltimetry._info(g)))
    end
    return Dict{String,Any}(string(k) => jsonable(metadata(t, k)) for k in ks)
end

function extract_h5_colmetadata(t)
    out = Dict{String,Dict{String,Any}}()
    cmk = colmetadatakeys(t)
    isempty(cmk) && return out
    for col in keys(cmk)
        cm = colmetadata(t, col)
        sub = Dict{String,Any}()
        for k in ("units", "long_name")
            haskey(cm, k) && (sub[k] = jsonable(cm[k]))
        end
        out[string(col)] = sub
    end
    return out
end

function build_column_metadata(
    vars::Vector{Variable},
    attrs::Vector{Attribute},
    h5_colmeta::Dict{String,Dict{String,Any}},
    col_names::Vector{String},
)
    vmap = Dict(string(v.name) => v for v in vars)
    amap = Dict(string(a.name) => a for a in attrs)
    delta_specs = Dict(
        "h_te_median_diff" => ("_h_te_median", "gtXX/land_segments/terrain/h_te_median", "h_te_median - h_te_best_fit_20m (computed in WGS84 before geoid shift)"),
        "h_te_min_diff"    => ("_h_te_min",    "gtXX/land_segments/terrain/h_te_min",    "h_te_min - h_te_best_fit_20m (computed in WGS84 before geoid shift)"),
        "dem_h_diff"       => ("_dem_h",       "gtXX/land_segments/dem_h",               "dem_h - h_te_best_fit_20m (computed in WGS84 before geoid shift)"),
    )
    meta = Dict{String,Any}()
    is_20m(path) = endswith(path, "_20m") || endswith(path, "subset_te_flag") || endswith(path, "subset_can_flag")
    for c in col_names
        entry = Dict{String,Any}()
        if c == "geometry"
            entry["source"] = "gtXX/land_segments/longitude_20m, gtXX/land_segments/latitude_20m"
            entry["resolution"] = "20m"
            entry["crs"] = "OGC:CRS84"
            entry["transform"] = "WellKnownGeometry.getwkb(Point(lon, lat)) -> Parquet 2.11 GeometryType (GeoParquet 2.0)"
        elseif c == "height"
            haskey(h5_colmeta, c) && merge!(entry, h5_colmeta[c])
            entry["source"] = "gtXX/land_segments/terrain/h_te_best_fit_20m"
            entry["resolution"] = "20m"
            entry["units"] = "m (EGM2008, EPSG:3855)"
            entry["transform"] = "SpaceAltimetry.to_egm2008! (Proj EPSG:4979 -> EPSG:3855)"
        elseif haskey(delta_specs, c)
            raw_key, src, tr = delta_specs[c]
            haskey(h5_colmeta, raw_key) && merge!(entry, h5_colmeta[raw_key])
            entry["source"] = src
            entry["resolution"] = "100m repeated x5 to 20m"
            entry["units"] = "m (relative to height)"
            entry["transform"] = tr
        elseif haskey(vmap, c)
            v = vmap[c]
            haskey(h5_colmeta, c) && merge!(entry, h5_colmeta[c])
            entry["source"] = "gtXX/" * v.path
            entry["resolution"] = is_20m(v.path) ? "20m" : "100m repeated x5 to 20m"
            entry["transform"] = v.f === identity ? "identity" : string(v.f)
        elseif haskey(amap, c)
            a = amap[c]
            entry["source"] = "gtXX/@" * a.attribute
            entry["resolution"] = "per-track attribute"
            entry["transform"] = a.f === identity ? "identity" : "mapped track attribute"
        end
        meta[c] = entry
    end
    return meta
end

function make_wkb_points(lon::AbstractVector, lat::AbstractVector)
    return Vector{UInt8}[
        GeoFormatTypes.val(WellKnownGeometry.getwkb(GeoInterface.Point(Float64(x), Float64(y))))
        for (x, y) in zip(lon, lat)
    ]
end

function sql_kv_literal(kv::AbstractDict{String,String})
    esc(s) = "'" * replace(s, "'" => "''") * "'"
    return "{" * join(["$(esc(k)): $(esc(v))" for (k, v) in sort!(collect(kv); by = first)], ", ") * "}"
end

# Row order of the written files.
const ORDER_BY = "track, datetime, segment_id_beg"

function write_parquet_duckdb(
    path::AbstractString,
    df::DataFrame,
    kv_meta::Dict{String,String};
    compression_level::Int = 3,
)
    mkpath(dirname(abspath(path)))
    if nrow(df) == 0
        # 0-byte marker file records that this granule was processed and held no valid points.
        open(path, "w") do _ end
        return 0
    end
    SpaceAltimetry.materialize!(df)
    tmp = path * ".tmp." * string(getpid())
    con = DBInterface.connect(DuckDB.DB)
    try
        DuckDB.register_data_frame(con, df, "archive_tbl")
        # Parquet V2 + GeoParquet 2.0 + ZSTD: native GeometryType(OGC:CRS84), GeoStatistics, BYTE_STREAM_SPLIT.
        # `longitude`/`latitude` are only kept in `df` for tiling; the geometry holds them.
        sql = """
        COPY (
            SELECT ST_GeomFromWKB(_wkb)::GEOMETRY('OGC:CRS84') AS geometry, * EXCLUDE (_wkb, longitude, latitude)
            FROM archive_tbl
            ORDER BY $ORDER_BY
        )
        TO '$(replace(tmp, "'" => "''"))'
        (FORMAT PARQUET, PARQUET_VERSION V2, GEOPARQUET_VERSION 'V2',
         COMPRESSION ZSTD, COMPRESSION_LEVEL $(compression_level),
         KV_METADATA $(sql_kv_literal(kv_meta)))
        """
        DBInterface.execute(con, sql)
    finally
        DBInterface.close!(con)
    end
    mv(tmp, path; force = true)
    return filesize(path)
end

"""
    has_data(granule_path) -> Bool

Whether the granule has any `land_segments`; `table()` throws for granules without them.
"""
has_data(granule_path::AbstractString) = SpaceAltimetry.HDF5.h5open(granule_path, "r") do f
    any(t -> haskey(f, t) && haskey(f[t], "land_segments"), ("gt1l", "gt1r", "gt2l", "gt2r", "gt3l", "gt3r"))
end

"""
    build_atl08(granule_path) -> NamedTuple

Read and transform one granule into the archive frame `df` and its footer metadata.
`df` holds the output columns, `_wkb` (the geometry) and the raw `longitude`/`latitude`,
which are only used for tiling and are not written. Works for granules without valid
points as well (zero rows, same columns).
"""
function build_atl08(granule_path::AbstractString)
    g = granule(granule_path)
    vars = atl08_archive_variables()
    attrs = atl08_archive_attributes()
    t = table(g; variables = vars, attributes = attrs)
    df, table_meta, h5_colmeta = try
        DataFrame(t), extract_table_metadata(t, g), extract_h5_colmetadata(t)
    finally
        close(t)
    end

    # Minimal filter only: drop unmeasured 20 m sub-segments (nodata lon/lat/height).
    # All quality, saturation, cloud, and snow flags are preserved as columns.
    keep = .!ismissing.(df.longitude) .& .!ismissing.(df.latitude) .& .!ismissing.(df.height)
    df = df[keep, :]

    delta_src = [:_h_te_median, :_h_te_min, :_dem_h]
    df.longitude = Float32.(df.longitude)
    df.latitude = Float32.(df.latitude)
    df.height = Float32.(df.height)
    bbox = nrow(df) == 0 ? nothing :
           Float64[minimum(df.longitude), minimum(df.latitude), maximum(df.longitude), maximum(df.latitude)]

    # Compute all auxiliary height offsets in WGS84 BEFORE converting `height` to EGM2008,
    # so `height` is the single absolute elevation (EGM2008) and every other height is relative to it.
    for (src, dst) in (
        (:_h_te_median, :h_te_median_diff),
        (:_h_te_min, :h_te_min_diff),
        (:_dem_h, :dem_h_diff),
    )
        df[!, dst] = Union{Float32,Missing}[
            ismissing(v) ? missing : Float32(v - h) for (v, h) in zip(df[!, src], df.height)
        ]
    end

    nrow(df) > 0 && SpaceAltimetry.to_egm2008!(df)

    # Pack (lon, lat) into WKB Point; the raw coordinate columns are not written.
    df[!, :_wkb] = make_wkb_points(df.longitude, df.latitude)
    select!(df, Not(delta_src))

    out_cols = vcat(["geometry"], setdiff(names(df), ["_wkb", "longitude", "latitude"]))
    archive_meta = Dict{String,Any}(
        "package" => "SpaceAltimetry v$(pkgversion(SpaceAltimetry))",
        "script" => basename(@__FILE__),
        "created_utc" => Dates.format(now(UTC), dateformat"yyyy-mm-ddTHH:MM:SS") * "Z",
        "crs_horizontal" => "OGC:CRS84",
        "crs_vertical" => "EPSG:3855 (EGM2008)",
        "height_conversion" => "SpaceAltimetry.to_egm2008! (Proj EPSG:4979 -> EPSG:3855)",
        "row_filter" => "non-missing longitude, latitude, height (h_te_best_fit_20m); all quality/saturation/cloud/snow/beam rows kept",
        "bbox" => bbox,
        "nrow" => nrow(df),
    )
    col_meta = build_column_metadata(vars, attrs, h5_colmeta, out_cols)
    return (; df, table_meta, archive_meta, col_meta, out_cols)
end

kv_metadata(table_meta, archive_meta, col_meta) = Dict(
    "spacealtimetry:metadata" => JSON.json(table_meta),
    "spacealtimetry:archive"  => JSON.json(archive_meta),
    "spacealtimetry:columns"  => JSON.json(col_meta),
)

function archive_atl08(granule_path::AbstractString, out_path::AbstractString)
    b = build_atl08(granule_path)
    nbytes = write_parquet_duckdb(out_path, b.df, kv_metadata(b.table_meta, b.archive_meta, b.col_meta))
    return (; rows = nrow(b.df), cols = length(b.out_cols), bytes = nbytes, path = out_path)
end

function main(args)
    length(args) <= 2 || error("Usage: archive_atl08.jl [granule.h5] [out.parquet]")
    granule_path = length(args) >= 1 ? args[1] : DEFAULT_GRANULE
    out_path = if length(args) >= 2
        args[2]
    else
        joinpath(@__DIR__, splitext(basename(granule_path))[1] * ".parquet")
    end

    t0 = time()
    res = archive_atl08(granule_path, out_path)
    dt = round(time() - t0; digits = 2)
    bpr = res.rows > 0 ? round(res.bytes / res.rows; digits = 1) : 0.0
    println("ATL08 archived: $(res.path)")
    println("  granule: $(basename(granule_path))")
    println("  rows=$(res.rows), cols=$(res.cols), size=$(round(res.bytes / 1e3; digits = 1)) KB ($(bpr) B/row), wall=$(dt) s")
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end
