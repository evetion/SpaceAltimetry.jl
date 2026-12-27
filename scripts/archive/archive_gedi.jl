#!/usr/bin/env julia
#=
Archive a GEDI L2A (v003) granule to GeoParquet 2.0 / Parquet V2 (ZSTD) using
SpaceAltimetry's `table()` API, WellKnownGeometry.jl, and DuckDB.jl.

Canonical archive format:
- Pure native-sensor archive: NO external raster sampling (WorldCover / COP-DEM)
  and NO aggressive sensitivity/degrade filtering at export time, so raw .h5
  granules can be safely deleted after archiving while preserving degraded orbits
  and alternative ground algorithms (a1, a2, a5, a10) for offline rescue.
- Keeps GEDI v003's native Euler attitude angles (`YPR`) and analytic pointing /
  range partials (`dRPYTdLLA`) so degraded orbits can be corrected analytically
  without needing GEDI L1B.
- Stores coordinates once as a native Parquet 2.11 `GeometryType(OGC:CRS84)` /
  GeoParquet 2.0 `geometry` column (2D WKB Point via `WellKnownGeometry.getwkb`),
  dropping raw `longitude`/`latitude` columns to avoid duplicating coordinates.
- Stores `height` as the single absolute elevation in **EGM2008 (EPSG:3855)**
  using GEDI's own native `geophys_corr/geoid` (EGM2008 tide-free — fast,
  offline, matches Proj `EPSG:3855` to about 2 cm, with Proj fallback only if `geoid`
  is missing). Every other elevation (`elev_a{1,2,5,10}_diff`, `canopy_top_diff`,
  `dem_diff`, `rh0..rh98`) is stored **relative to `height`**, so vertical datum
  cancels out across all auxiliary elevation columns.
- Works around the GEDI v003 HDF5 bug where `selected_algorithm` carries a stale
  `valid_range = [1, 6]` attribute while group `10` is active (recovering `10`
  cleanly whenever `l2_algrunflag == true` and `selected_algorithm` reads `missing`).
- Embeds full provenance in Parquet footer `KV_METADATA`:
    * `spacealtimetry:metadata` — full `DataAPI.metadata(table(g))` (granule info + HDF5 file attrs)
    * `spacealtimetry:archive`  — package version, CRS, height conversion, row filter, bbox, nrow
    * `spacealtimetry:columns`  — per-column HDF5 source path, units, long_name, and transform/formula
- Atomic write (`<out>.tmp.<pid>` -> `<out>`), safe for parallel per-granule archiving.
- Writes a 0-byte marker file if no valid rows survive.

Usage:
    julia --project=scripts/archive scripts/archive/archive_gedi.jl [granule.h5] [out.parquet]

Defaults (when called with no arguments):
    granule = test/data/GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003.h5
    out     = scripts/archive/GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003.parquet
=#

using Dates
using DataFrames
using DBInterface
using DuckDB
using GeoFormatTypes
using GeoInterface
using JSON
using SpaceAltimetry
using SpaceAltimetry.H5Tables: Attribute, SliceRow, ToBool, ToDateTimeConst, Variable
using Tables
using WellKnownGeometry

const REPO_ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const DEFAULT_GRANULE = joinpath(
    REPO_ROOT, "test", "data",
    "GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003.h5",
)

"""
    gedi_archive_variables(g) -> Vector{Variable}

All native GEDI L2A v003 variables to keep in the permanent archive.
"""
function gedi_archive_variables(g)
    return Variable[
        # ── Shot identity, coordinates, ground elevation & timing ────────────
        # Unique 64-bit shot ID (orbit + beam + sub-orbit + shot index); exact ordering & L2B/L4A join key.
        Variable(:shot_number, "shot_number", UInt64),
        # Footprint center coordinates of the selected lowest mode (WGS84); packed into WKB `geometry` and dropped.
        Variable(:longitude, "lon_lowestmode", Float64),
        Variable(:latitude, "lat_lowestmode", Float64),
        # Primary bare-earth elevation of the selected lowest mode (m, converted to EGM2008 via native geoid).
        Variable(:height, "elev_lowestmode", Float32),
        # Native EGM2008 geoid height above WGS84 ellipsoid (m, tide-free); used for offline EGM2008 conversion
        # (within about 2 cm of Proj EPSG:3855) and kept (~0.5 B/row) so WGS84 ellipsoid is always recoverable.
        Variable(:geoid, "geophys_corr/geoid", Float32),
        # TanDEM-X DEM elevation at footprint (stored as `dem_diff = digital_elevation_model - height` below
        # so it is datum-independent and compresses well; used for gross-outlier sanity checks).
        Variable(:_dem, "digital_elevation_model", Float32),
        # UTC timestamp for seasonality and orbit grouping.
        Variable(:datetime, "delta_time", Float64, ToDateTimeConst(SpaceAltimetry.t_offset)),
        # Full Float64 seconds since 2018-01-01T00:00:00Z (sub-second timing for orbit drift splines).
        Variable(:delta_time, "delta_time", Float64),
        # Numeric beam ID (0,1,2,3,5,6,8,11 -> "BEAM0000".."BEAM1011"); also expanded to `track` below.
        Variable(:beam, "beam", UInt16),

        # ── 3D geolocation errors, viewing geometry & orbital/pointing partials
        # Per-shot 3D geolocation uncertainties (vertical + horizontal).
        Variable(:height_error, "elevation_bin0_error", Float32),
        Variable(:lat_error, "latitude_bin0_error", Float32),
        Variable(:lon_error, "longitude_bin0_error", Float32),
        # Off-nadir beam elevation (rad, up to ~6 deg off-nadir) and azimuth (rad); drives slope shift.
        Variable(:local_beam_elevation, "geolocation/local_beam_elevation", Float32),
        Variable(:local_beam_azimuth, "geolocation/local_beam_azimuth", Float32),
        # Euler orientation angles (deg) from LVLH to GEDI optical bench frame (for orbit/attitude diagnostics).
        Variable(:_yaw, "geolocation/partials/YPR", Float64, SliceRow(1)),
        Variable(:_pitch, "geolocation/partials/YPR", Float64, SliceRow(2)),
        Variable(:_roll, "geolocation/partials/YPR", Float64, SliceRow(3)),
        # Analytic partials of Roll, Pitch, Yaw, and Range w.r.t. (lon, lat, alt) shifts (`dRPYTdLLA`):
        # lets an orbit solver invert exact (d_roll, d_pitch, d_range) on degraded orbits without GEDI L1B.
        # Ordered in file as: 1-3 roll/(lon,lat,alt), 4-6 pitch/(lon,lat,alt), 7-9 yaw/(lon,lat,alt), 10-12 range/(lon,lat,alt).
        Variable(:_droll_lon, "geolocation/partials/dRPYTdLLA", Float64, SliceRow(1)),
        Variable(:_droll_lat, "geolocation/partials/dRPYTdLLA", Float64, SliceRow(2)),
        Variable(:_droll_alt, "geolocation/partials/dRPYTdLLA", Float64, SliceRow(3)),
        Variable(:_dpitch_lon, "geolocation/partials/dRPYTdLLA", Float64, SliceRow(4)),
        Variable(:_dpitch_lat, "geolocation/partials/dRPYTdLLA", Float64, SliceRow(5)),
        Variable(:_dpitch_alt, "geolocation/partials/dRPYTdLLA", Float64, SliceRow(6)),
        Variable(:_drange_alt, "geolocation/partials/dRPYTdLLA", Float64, SliceRow(12)),

        # ── Quality, degradation & bias flags (v003 complete set) ────────────
        # Version 3 quality flag (includes sensitivity_a2 > 0.95 land / > 0.98 tropical forest).
        Variable(:quality, SpaceAltimetry.gedi_quality_path(g), UInt8, ToBool()),
        # Version 2-equivalent quality flag; kept alongside rel3 so tropical sensitivity can be relaxed later.
        Variable(:quality_rel2, "l2a_quality_flag_rel2", UInt8, ToBool()),
        # NEW in v003: selected algorithm ran cleanly (rx_algrunflag, zcross>0, toploc>0, 0<sensitivity<1).
        Variable(:l2_algrunflag, "l2_algrunflag", UInt8, ToBool()),
        # Indicates lowest mode is within 300 m of DEM or MSS.
        Variable(:surface, "surface_flag", UInt8, ToBool()),
        # Geolocation stale-return flag (0 = nominal).
        Variable(:stale_return, "geolocation/stale_return_flag", UInt8, ToBool()),
        # Exact 2-digit pointing/GPS/maneuver/clock-drift code (0=nominal, 3X-9X attitude, X1 maneuver, X5 clock drift).
        # Critical for knowing exact start/end timestamps of orbit glitches and which degraded orbits are rescuable.
        Variable(:degrade_flag, "degrade_flag", UInt8),
        # NASA flag indicating mildly degraded shots still recommended for inclusion.
        Variable(:degrade_include, "geolocation/degrade_include_flag", UInt8, ToBool()),
        # Direct flag for the 4-bin (~60 cm) ranging bias (replaces hardcoded pre-2020-02-06 beam date cutoffs).
        Variable(:elevation_bias_flag, "elevation_bias_flag", UInt8, ToBool()),
        # Receive waveform basic assessment flag.
        Variable(:rx_assess_quality, "rx_assess/quality_flag", UInt8, ToBool()),
        # Number of consecutive clipped waveform bins; flags saturated specular water returns.
        Variable(:rx_clipbin_count, "rx_assess/rx_clipbin_count", UInt16),

        # ── Alternative ground algorithms (a1, a2, a5, a10) ──────────────────
        # Selected algorithm setting group (1, 2, 5, or 10; v003 valid_range=[1,6] masks 10 -> recovered below).
        Variable(:selected_algorithm, "selected_algorithm", UInt8),
        # Index of the waveform mode selected as ground.
        Variable(:selected_mode, "selected_mode", UInt8),
        # NEW in v003: status/confidence of ground-mode selection.
        Variable(:selected_mode_flag, "selected_mode_flag", UInt8),
        # Ground heights from all 4 v003 algorithm setting groups (stored as deltas vs `height` below):
        # false below-ground noise triggers under dense tropical forest (e.g. Sumatra pits) cause sharp
        # disagreement between a1/a2 and a5/a10, letting us detect blunders or switch algorithms offline.
        Variable(:_elev_a1, "geolocation/elev_lowestmode_a1", Float32),
        Variable(:_elev_a2, "geolocation/elev_lowestmode_a2", Float32),
        Variable(:_elev_a5, "geolocation/elev_lowestmode_a5", Float32),
        Variable(:_elev_a10, "geolocation/elev_lowestmode_a10", Float32),
        # Version 3 quality flag of each algorithm setting group: tells whether an alternative ground
        # height above is usable when switching algorithms offline (`quality` is the one of the selected group).
        Variable(:quality_a1, "geolocation/l2a_quality_flag_rel3_a1", UInt8, ToBool()),
        Variable(:quality_a2, "geolocation/l2a_quality_flag_rel3_a2", UInt8, ToBool()),
        Variable(:quality_a5, "geolocation/l2a_quality_flag_rel3_a5", UInt8, ToBool()),
        Variable(:quality_a10, "geolocation/l2a_quality_flag_rel3_a10", UInt8, ToBool()),
        # Algorithm-2 beam sensitivity (used directly by l2a_quality_flag_rel3) and mode count.
        Variable(:sensitivity_a2, "geolocation/sensitivity_a2", Float32),
        Variable(:nmodes_a2, "geolocation/num_detectedmodes_a2", UInt8),

        # ── Waveform SNR, energy & canopy structure ──────────────────────────
        # Maximum canopy cover penetrable by the selected algorithm.
        Variable(:sensitivity, "sensitivity", Float32),
        # Number of detected modes in the waveform (populated consistently across all 2019-2026 in v003).
        Variable(:nmodes, "num_detectedmodes", UInt8),
        # Total integrated return energy.
        Variable(:intensity, "energy_total", Float32),
        # Peak return amplitude & corrected noise SD (rx_maxamp / sd_corrected >= 8 is the L3 SNR threshold).
        Variable(:rx_maxamp, "rx_assess/rx_maxamp", Float32),
        Variable(:sd_corrected, "rx_assess/sd_corrected", Float32),
        # Canopy top elevation (stored as canopy_top_diff = elev_highestreturn - height below).
        Variable(:_elev_highest, "elev_highestreturn", Float32),
        # 5 compact RH quantiles (out of 101): vertical canopy distribution & slope waveform stretch (rh98 - rh0).
        Variable(:rh0, "rh", Float32, SliceRow(1)),
        Variable(:rh50, "rh", Float32, SliceRow(51)),
        Variable(:rh75, "rh", Float32, SliceRow(76)),
        Variable(:rh95, "rh", Float32, SliceRow(96)),
        Variable(:rh98, "rh", Float32, SliceRow(99)),
        # Solar elevation (deg; night vs daytime background noise).
        Variable(:sun_angle, "solar_elevation", Float32),

        # ── Native surface context (1 byte each, no external raster sampling) ─
        # Fixed in v003: acquisition-day deciduous leaf-off flag (useful for seasonal forest penetration).
        Variable(:leaf_off_flag, "land_cover_data/leaf_off_flag", UInt8),
        # Percent seasonal surface water persistence (0-100; flags seasonal floodplains like Tonle Sap).
        Variable(:water_persistence, "land_cover_data/landsat_water_persistence", UInt8),
        # Built-up area fraction inside the footprint (0-100; useful for urban roof-hit flagging).
        Variable(:urban_proportion, "land_cover_data/urban_proportion", UInt8),
        # Native WorldCover class bundled in GEDI v003 (1 byte; no external sampling needed).
        Variable(:worldcover_class, "land_cover_data/worldcover_class", UInt8),
    ]
end

"""
    gedi_archive_attributes() -> Vector{Attribute}

Per-beam constant attributes attached as columns.
"""
function gedi_archive_attributes()
    return Attribute[
        # Full-power vs coverage laser beam (full-power beams penetrate dense canopy better).
        Attribute(:strong_beam, "description", x -> occursin("Full power", x)),
    ]
end

beam_name(b::Integer) = "BEAM" * lpad(string(b, base = 2), 4, '0')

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
        "elev_a1_diff"    => ("_elev_a1",      "BEAMXXXX/geolocation/elev_lowestmode_a1",  "elev_lowestmode_a1 - elev_lowestmode (WGS84)"),
        "elev_a2_diff"    => ("_elev_a2",      "BEAMXXXX/geolocation/elev_lowestmode_a2",  "elev_lowestmode_a2 - elev_lowestmode (WGS84)"),
        "elev_a5_diff"    => ("_elev_a5",      "BEAMXXXX/geolocation/elev_lowestmode_a5",  "elev_lowestmode_a5 - elev_lowestmode (WGS84)"),
        "elev_a10_diff"   => ("_elev_a10",     "BEAMXXXX/geolocation/elev_lowestmode_a10", "elev_lowestmode_a10 - elev_lowestmode (WGS84)"),
        "canopy_top_diff" => ("_elev_highest", "BEAMXXXX/elev_highestreturn",              "elev_highestreturn - elev_lowestmode (WGS84)"),
        "dem_diff"        => ("_dem",          "BEAMXXXX/digital_elevation_model",         "digital_elevation_model - elev_lowestmode (WGS84), missing where the DEM has no data (-999999)"),
    )
    partial_specs = Dict(
        "yaw"        => ("_yaw",        "BEAMXXXX/geolocation/partials/YPR",       "SliceRow(1) -> Float32 (deg)"),
        "pitch"      => ("_pitch",      "BEAMXXXX/geolocation/partials/YPR",       "SliceRow(2) -> Float32 (deg)"),
        "roll"       => ("_roll",       "BEAMXXXX/geolocation/partials/YPR",       "SliceRow(3) -> Float32 (deg)"),
        "droll_lon"  => ("_droll_lon",  "BEAMXXXX/geolocation/partials/dRPYTdLLA", "SliceRow(1) -> Float32 (arcsec/deg)"),
        "droll_lat"  => ("_droll_lat",  "BEAMXXXX/geolocation/partials/dRPYTdLLA", "SliceRow(2) -> Float32 (arcsec/deg)"),
        "droll_alt"  => ("_droll_alt",  "BEAMXXXX/geolocation/partials/dRPYTdLLA", "SliceRow(3) -> Float32 (arcsec/m)"),
        "dpitch_lon" => ("_dpitch_lon", "BEAMXXXX/geolocation/partials/dRPYTdLLA", "SliceRow(4) -> Float32 (arcsec/deg)"),
        "dpitch_lat" => ("_dpitch_lat", "BEAMXXXX/geolocation/partials/dRPYTdLLA", "SliceRow(5) -> Float32 (arcsec/deg)"),
        "dpitch_alt" => ("_dpitch_alt", "BEAMXXXX/geolocation/partials/dRPYTdLLA", "SliceRow(6) -> Float32 (arcsec/m)"),
        "drange_alt" => ("_drange_alt", "BEAMXXXX/geolocation/partials/dRPYTdLLA", "SliceRow(12) -> Float32 (m/m)"),
    )
    meta = Dict{String,Any}()
    for c in col_names
        entry = Dict{String,Any}()
        if c == "geometry"
            entry["source"] = "BEAMXXXX/lon_lowestmode, BEAMXXXX/lat_lowestmode"
            entry["crs"] = "OGC:CRS84"
            entry["transform"] = "WellKnownGeometry.getwkb(Point(lon, lat)) -> Parquet 2.11 GeometryType (GeoParquet 2.0)"
        elseif c == "height"
            haskey(h5_colmeta, c) && merge!(entry, h5_colmeta[c])
            entry["source"] = "BEAMXXXX/elev_lowestmode"
            entry["units"] = "m (EGM2008, EPSG:3855)"
            entry["transform"] = "elev_lowestmode - geophys_corr/geoid (Proj fallback if geoid missing)"
        elseif c == "track"
            entry["source"] = "BEAMXXXX/beam"
            entry["transform"] = "BEAM + 4-bit binary of beam uint16 (e.g. 5 -> BEAM0101)"
        elseif c == "selected_algorithm"
            haskey(h5_colmeta, c) && merge!(entry, h5_colmeta[c])
            entry["source"] = "BEAMXXXX/selected_algorithm"
            entry["transform"] = "missing -> UInt8(10) when l2_algrunflag == true (v003 stale valid_range=[1,6] fix)"
        elseif haskey(delta_specs, c)
            raw_key, src, tr = delta_specs[c]
            haskey(h5_colmeta, raw_key) && merge!(entry, h5_colmeta[raw_key])
            entry["source"] = src
            entry["units"] = "m (relative to height)"
            entry["transform"] = tr
        elseif haskey(partial_specs, c)
            raw_key, src, tr = partial_specs[c]
            haskey(h5_colmeta, raw_key) && merge!(entry, h5_colmeta[raw_key])
            entry["source"] = src
            entry["transform"] = tr
        elseif haskey(vmap, c)
            v = vmap[c]
            haskey(h5_colmeta, c) && merge!(entry, h5_colmeta[c])
            entry["source"] = "BEAMXXXX/" * v.path
            entry["transform"] = v.f === identity ? "identity" : string(v.f)
        elseif haskey(amap, c)
            a = amap[c]
            entry["source"] = "BEAMXXXX/@" * a.attribute
            entry["transform"] = "mapped beam attribute"
        end
        meta[c] = entry
    end
    return meta
end

const PARTIALS = ("geolocation/partials/YPR", "geolocation/partials/dRPYTdLLA")

# No data in `digital_elevation_model`; the file doesn't give it as `_FillValue`.
const DEM_NODATA = -999999f0

"""
    incomplete_beams(granule_path) -> Vector{String}

Beams whose attitude angles and partials don't have one record per shot. Some granules miss
a record in one of the beams (e.g. O01754_04, BEAM0001), and nothing in the file tells which.
"""
incomplete_beams(granule_path::AbstractString) = SpaceAltimetry.HDF5.h5open(granule_path, "r") do f
    filter(filter(startswith("BEAM"), keys(f))) do b
        any(p -> haskey(f[b], p) && size(f[b][p], 2) != length(f[b]["shot_number"]), PARTIALS)
    end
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
const ORDER_BY = "track, delta_time, shot_number"

function write_parquet_duckdb(
    path::AbstractString,
    df::DataFrame,
    kv_meta::Dict{String,String};
    compression_level::Int = 3,
)
    mkpath(dirname(abspath(path)))
    if nrow(df) == 0
        # 0-byte marker file records that this granule was processed and held no valid shots.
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

Whether the granule has any beam group; `table()` throws for granules without them.
"""
has_data(granule_path::AbstractString) = SpaceAltimetry.HDF5.h5open(granule_path, "r") do f
    any(startswith("BEAM"), keys(f))
end

"""
    build_gedi(granule_path) -> NamedTuple

Read and transform one granule into the archive frame `df` and its footer metadata.
`df` holds the output columns, `_wkb` (the geometry) and the raw `longitude`/`latitude`,
which are only used for tiling and are not written. Works for granules without valid
shots as well (zero rows, same columns).
"""
function build_gedi(granule_path::AbstractString)
    g = granule(granule_path)
    vars = gedi_archive_variables(g)
    attrs = gedi_archive_attributes()
    skip = incomplete_beams(granule_path)
    isempty(skip) || @warn "$(g.id): skipped $(join(skip, ", ")), without one attitude record per shot"
    t = table(g; tracks = filter(!in(skip), SpaceAltimetry.default_tracks(g)), variables = vars, attributes = attrs)
    df, table_meta, h5_colmeta = try
        DataFrame(t), extract_table_metadata(t, g), extract_h5_colmetadata(t)
    finally
        close(t)
    end

    # Minimal filter only: drop shots with missing coordinates/height, failed algorithm run,
    # or >300 m off DEM (`surface == false`). Keep degraded orbits (`degrade_flag != 0`) and
    # lower-sensitivity shots (`quality == false`) so they remain available for offline rescue.
    keep = .!ismissing.(df.longitude) .& .!ismissing.(df.latitude) .& .!ismissing.(df.height) .&
           coalesce.(df.surface, false) .& coalesce.(df.l2_algrunflag, false)
    df = df[keep, :]

    delta_src = [:_elev_a1, :_elev_a2, :_elev_a5, :_elev_a10, :_elev_highest, :_dem]
    partial_src = [:_yaw, :_pitch, :_roll, :_droll_lon, :_droll_lat, :_droll_alt, :_dpitch_lon, :_dpitch_lat, :_dpitch_alt, :_drange_alt]
    drop_cols = vcat(delta_src, partial_src)

    df.longitude = Float64.(df.longitude)
    df.latitude = Float64.(df.latitude)
    df.height = Float32.(df.height)
    bbox = nrow(df) == 0 ? nothing :
           Float64[minimum(df.longitude), minimum(df.latitude), maximum(df.longitude), maximum(df.latitude)]

    # Standard beam name ("BEAM0000".."BEAM1011") matching mlgdem's `track` convention.
    df.track = String[ismissing(b) ? "" : beam_name(b) for b in df.beam]

    # Recover v003 algorithm group 10 masked to `missing` by the stale HDF5 valid_range=[1, 6].
    # Since l2_algrunflag == true here and v003 only has groups {1, 2, 5, 10}, missing -> 10.
    df.selected_algorithm = UInt8[ismissing(a) ? UInt8(10) : UInt8(a) for a in df.selected_algorithm]

    # Compute all auxiliary height offsets in WGS84 BEFORE converting `height` to EGM2008,
    # so `height` is the single absolute elevation (EGM2008) and every other height is relative to it.
    for (src, dst) in (
        (:_elev_a1, :elev_a1_diff),
        (:_elev_a2, :elev_a2_diff),
        (:_elev_a5, :elev_a5_diff),
        (:_elev_a10, :elev_a10_diff),
        (:_elev_highest, :canopy_top_diff),
        (:_dem, :dem_diff),
    )
        df[!, dst] = Union{Float32,Missing}[
            ismissing(v) || v == DEM_NODATA ? missing : Float32(v - h) for (v, h) in zip(df[!, src], df.height)
        ]
    end

    # Downcast attitude angles and pointing partials from Float64 -> Float32 (plenty of precision, half the bytes).
    for (src, dst) in (
        (:_yaw, :yaw), (:_pitch, :pitch), (:_roll, :roll),
        (:_droll_lon, :droll_lon), (:_droll_lat, :droll_lat), (:_droll_alt, :droll_alt),
        (:_dpitch_lon, :dpitch_lon), (:_dpitch_lat, :dpitch_lat), (:_dpitch_alt, :dpitch_alt),
        (:_drange_alt, :drange_alt),
    )
        df[!, dst] = Union{Float32,Missing}[ismissing(v) ? missing : Float32(v) for v in df[!, src]]
    end

    # Fast offline conversion via GEDI's internal EGM2008 geoid; fall back to Proj only if missing.
    miss_g = ismissing.(df.geoid)
    if any(miss_g)
        sub = df[miss_g, [:latitude, :longitude, :height]]
        SpaceAltimetry.to_egm2008!(sub)
        df.height[miss_g] .= sub.height
    end
    ok_g = .!miss_g
    df.height[ok_g] .= Float32.(df.height[ok_g] .- df.geoid[ok_g])

    # Pack (lon, lat) into WKB Point; the raw coordinate columns are not written.
    df[!, :_wkb] = make_wkb_points(df.longitude, df.latitude)
    select!(df, Not(drop_cols))

    out_cols = vcat(["geometry"], setdiff(names(df), ["_wkb", "longitude", "latitude"]))
    archive_meta = Dict{String,Any}(
        "package" => "SpaceAltimetry v$(pkgversion(SpaceAltimetry))",
        "script" => basename(@__FILE__),
        "created_utc" => Dates.format(now(UTC), dateformat"yyyy-mm-ddTHH:MM:SS") * "Z",
        "crs_horizontal" => "OGC:CRS84",
        "crs_vertical" => "EPSG:3855 (EGM2008)",
        "height_conversion" => "elev_lowestmode - geophys_corr/geoid (native EGM2008 tide-free; Proj fallback if geoid missing)",
        "row_filter" => "non-missing lon/lat/height, surface_flag == true, l2_algrunflag == true; degraded & lower-sensitivity shots kept",
        "bbox" => bbox,
        "nrow" => nrow(df),
    )
    isempty(skip) || (archive_meta["skipped_beams"] = skip)
    col_meta = build_column_metadata(vars, attrs, h5_colmeta, out_cols)
    return (; df, table_meta, archive_meta, col_meta, out_cols)
end

kv_metadata(table_meta, archive_meta, col_meta) = Dict(
    "spacealtimetry:metadata" => JSON.json(table_meta),
    "spacealtimetry:archive"  => JSON.json(archive_meta),
    "spacealtimetry:columns"  => JSON.json(col_meta),
)

function archive_gedi(granule_path::AbstractString, out_path::AbstractString)
    b = build_gedi(granule_path)
    nbytes = write_parquet_duckdb(out_path, b.df, kv_metadata(b.table_meta, b.archive_meta, b.col_meta))
    return (; rows = nrow(b.df), cols = length(b.out_cols), bytes = nbytes, path = out_path)
end

function main(args)
    length(args) <= 2 || error("Usage: archive_gedi.jl [granule.h5] [out.parquet]")
    granule_path = length(args) >= 1 ? args[1] : DEFAULT_GRANULE
    out_path = if length(args) >= 2
        args[2]
    else
        joinpath(@__DIR__, splitext(basename(granule_path))[1] * ".parquet")
    end

    t0 = time()
    res = archive_gedi(granule_path, out_path)
    dt = round(time() - t0; digits = 2)
    bpr = res.rows > 0 ? round(res.bytes / res.rows; digits = 1) : 0.0
    println("GEDI archived: $(res.path)")
    println("  granule: $(basename(granule_path))")
    println("  rows=$(res.rows), cols=$(res.cols), size=$(round(res.bytes / 1e3; digits = 1)) KB ($(bpr) B/row), wall=$(dt) s")
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end
