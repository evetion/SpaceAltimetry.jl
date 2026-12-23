const t_offset = 1514764800  # Time delta since Jan 1 00:00 2018.

"""
    points(g::GEDI_Granule{:GEDI02_A}; tracks=gedi_tracks, step=1, canopy=false, ground=true, filtered=true)

!!! warning "Deprecated"
    `points` is deprecated, use [`table`](@ref) instead. See the migration guide.

Retrieve the points for a given GEDI Level 2A (Geolocated Elevation and Height Metrics) granule as a list of namedtuples, one for each beam.
The names of the tuples are based on the following fields:

| Column             | Field                          | Description                                            | Units                        |
|:------------------ |:------------------------------ |:------------------------------------------------------ |:---------------------------- |
| `longitude`        | `lon_lowestmode`               | Longitude of center, WGS84, East=+                     | decimal degrees              |
| `latitude`         | `lat_lowestmode`               | Latitude of center, WGS84, North=+                     | decimal degrees              |
| `height`           | `elev_lowestmode`              | Standard land-ice segment height                       | m above the WGS 84 ellipsoid |
| `height_error`     | `elevation_bin0_error`         | Error in elevation of bin 0                            | m                            |
| `datetime`         | `delta_time`                   | + `ancillary_data/atlas_sdp_gps_epoch` + `gps_offset`  | date-time                    |
| `quality`          | `quality_flag` (v2), `l2a_quality_flag_rel3` (v3) | Flag simpilfying selection of most useful data | 1 = high quality     |
| `surface`          | `surface_flag`                 | Indicates elev_lowestmode is within 300m of DEM or MSS | 1 = high quality             |
| `nmodes`           | `num_detectedmodes`            | Number of detected modes in rxwaveform                 | -                            |
| `intensity`        | `energy_total`                 | Integrated counts in the return waveform               | -                            |
| `sensitivity`      | `sensitivity`                  | Maxmimum canopy cover that can be penetrated           | -                            |
| `track`            | `BEAM0000` - `BEAM1011` groups | -                                                      | -                            |
| `strong_beam`      | `-`                            | "strong" (true) or "weak" (false) laser power          | -                            |
| `classification`   | `-`                            | "ground", "high_canopy"                                | -                            |
| `sun_angle`        | `solar_elevation`              | Sun angle                                              | degrees above horizon              |
| `height_reference` | `digital_elevation_model`      | TanDEM-X elevation at GEDI footprint location          | m above the WGS 84 ellipsoid |

You can combine the output in a `DataFrame` with `reduce(vcat, DataFrame.(points(g)))` if you
want to change the default arguments or `DataFrame(g)` with the default options.

Data is `filtered` by default based on[^l3], except for the sensitivity field, which can be manually filtered to be above 0.9 and below or equal to 1.0 to match[^l3].

[^l3]: Dubayah, R. O., S. B. Luthcke, T. J. Sabaka, J. B. Nicholas, S. Preaux, and M. A. Hofton. 2021. “GEDI L3 Gridded Land Surface Metrics, Version 2.” ORNL DAAC, November. https://doi.org/10.3334/ORNLDAAC/1952.
"""

function points(
    granule::GEDI_Granule{:GEDI02_A};
    tracks = gedi_tracks,
    step = 1,
    bbox::Union{Nothing,Extent} = nothing,
    ground = true,
    canopy = false,
    filtered = true,
)
    _points_depwarn()
    nts = HDF5.h5open(granule.url, "r") do file

        # Determine number of loops over tracks and ground and/or canopy
        ftracks = filter(track -> haskey(file, track), tracks)
        if ground && canopy
            grounds = (Bool(i % 2) for i = 1:length(ftracks)*2)
            ftracks = repeat(collect(ftracks), inner = 2)
        elseif ground || canopy
            grounds = Base.Iterators.repeated(ground, length(ftracks))
        else
            throw(ArgumentError("Choose at least one of `ground` or `canopy`"))
        end
        map(Tuple(zip(ftracks, grounds))) do (track, ground)
            track_nt = points(granule, file, track, step, bbox, ground, canopy, filtered)
            if !isempty(track_nt.height)
                track_nt.height[track_nt.height.==fill_value] .= NaN
            end
            track_nt
        end
    end
    PartitionedTable(nts, granule)
end

function points(
    granule::GEDI_Granule{:GEDI02_A},
    file::HDF5.H5DataStore,
    track::AbstractString,
    step = 1,
    bbox::Union{Nothing,Extent} = nothing,
    ground = true,
    canopy = false,
    filtered = true,
)
    group = open_group(file, track)

    if !isnothing(bbox)
        # find data that falls withing bbox
        if ground
            x = read_dataset(group, "lon_lowestmode")::Vector{Float64}
            y = read_dataset(group, "lat_lowestmode")::Vector{Float64}
        else
            x = read_dataset(group, "lon_highestreturn")::Vector{Float64}
            y = read_dataset(group, "lat_highestreturn")::Vector{Float64}
        end
        ind = (x .> bbox.X[1]) .& (y .> bbox.Y[1]) .& (x .< bbox.X[2]) .& (y .< bbox.Y[2])
        start = findfirst(ind)
        stop = findlast(ind)

        if isnothing(start)
            # no data found
            @warn "no data found within bbox of track $track in $(file.filename)"

            power = occursin("Full power", read_attribute(group, "description")::String)

            nt = (
                longitude = Float64[],
                latitude = Float64[],
                height = Float32[],
                height_error = Float32[],
                datetime = Dates.DateTime[],
                intensity = Float32[],
                sensitivity = Float32[],
                surface = BitVector(),
                quality = BitVector(),
                nmodes = UInt8[],
                track = Fill(track, 0),
                strong_beam = Fill(power, 0),
                classification = Fill(canopy ? "high_canopy" : "ground", 0),
                sun_angle = Float32[],
                height_reference = Float32[],
            )
            return nt
        end

        x = x[start:step:stop]
        y = y[start:step:stop]
    else
        start = 1
        stop = length(open_dataset(group, "lon_highestreturn"))

        if ground
            x = open_dataset(group, "lon_lowestmode")[start:step:stop]::Vector{Float64}
            y = open_dataset(group, "lat_lowestmode")[start:step:stop]::Vector{Float64}
        else
            x = open_dataset(group, "lon_highestreturn")[start:step:stop]::Vector{Float64}
            y = open_dataset(group, "lat_highestreturn")[start:step:stop]::Vector{Float64}
        end
    end

    # now that we have the start and stop extents
    height_error = open_dataset(group, "elevation_bin0_error")[start:step:stop]::Vector{Float32}
    height_reference = open_dataset(group, "digital_elevation_model")[start:step:stop]::Vector{Float32}
    height_reference[height_reference.==-999999.0] .= NaN
    intensity = open_dataset(group, "energy_total")[start:step:stop]::Vector{Float32}
    aid = open_dataset(group, "selected_algorithm")[start:step:stop]::Vector{UInt8}

    if canopy
        height = open_dataset(group, "elev_highestreturn")[start:step:stop]::Vector{Float32}
    else
        height = open_dataset(group, "elev_lowestmode")[start:step:stop]::Vector{Float32}
    end
    height[(height.<-1000.0).&(height.>25000.0)] .= NaN
    datetime = open_dataset(group, "delta_time")[start:step:stop]::Vector{Float64}

    # Quality
    quality = open_dataset(group, gedi_quality_path(granule))[start:step:stop]::Vector{UInt8}
    rx_assess_quality_flag = open_dataset(group, "rx_assess/quality_flag")[start:step:stop]::Vector{UInt8}
    degrade_flag = open_dataset(group, "degrade_flag")[start:step:stop]::Vector{UInt8}
    stale_return_flag = open_dataset(group, "geolocation/stale_return_flag")[start:step:stop]::Vector{UInt8}
    surface_flag = open_dataset(group, "surface_flag")[start:step:stop]::Vector{UInt8}
    nmodes = open_dataset(group, "num_detectedmodes")[start:step:stop]::Vector{UInt8}

    rx_maxamp = open_dataset(group, "rx_assess/rx_maxamp")[start:step:stop]::Vector{Float32}
    sd_corrected = open_dataset(group, "rx_assess/sd_corrected")[start:step:stop]::Vector{Float32}
    rx_maxamp_f = rx_maxamp ./ sd_corrected

    # Checks of the selected algorithm setting group, as in `GEDI.Quality`
    if gedi_version(granule) >= 3
        # rx_algrunflag, zcross > 0 and toploc > 0 of the selected group (plus
        # 0 < sensitivity < 1), combined by the product itself
        algorithm_ok = open_dataset(group, "l2_algrunflag")[start:step:stop] .!= 0
    else
        # rows whose selected algorithm has no group in the file fail
        algorithm_ok = falses(length(aid))
        for algorithm in gedi_algorithms(granule)
            am = aid .== algorithm
            zcross = open_dataset(group, "rx_processing_a$algorithm/zcross")[start:step:stop]
            toploc = open_dataset(group, "rx_processing_a$algorithm/toploc")[start:step:stop]
            algrun = open_dataset(group, "rx_processing_a$algorithm/rx_algrunflag")[start:step:stop]
            algorithm_ok[am] .= (algrun[am] .!= 0) .& (zcross[am] .> 0) .& (toploc[am] .> 0)
        end
    end

    sensitivity = open_dataset(group, "sensitivity")[start:step:stop]::Vector{Float32}
    sun_angle = open_dataset(group, "solar_elevation")[start:step:stop]::Vector{Float32}
    power = occursin("Full power", read_attribute(group, "description")::String)

    # Quality flags as defined by [^l3]
    m = trues(length(quality))
    if filtered
        m .&= rx_assess_quality_flag .!= 0
        m .&= surface_flag .!= 0
        m .&= stale_return_flag .== 0
        m .&= rx_maxamp_f .>= 8
        # m .& (1 .> sensitivity .> 0.9)
        m .&= algorithm_ok
        m .&= degrade_flag .== 0
        # m .&= zarange .<= 2
    end
    datetime = unix2datetime.(datetime .+ t_offset)

    nt = (
        longitude = x[m],
        latitude = y[m],
        height = height[m],
        height_error = height_error[m],
        datetime = datetime[m],
        intensity = intensity[m],
        sensitivity = sensitivity[m],
        surface = Bool.(surface_flag[m]),
        quality = Bool.(quality[m]),
        nmodes = nmodes[m],
        track = Fill(track, sum(m)),
        strong_beam = Fill(power, sum(m)),
        classification = Fill(canopy ? "high_canopy" : "ground", sum(m)),
        sun_angle = sun_angle[m],
        height_reference = height_reference[m],
        # range = zarange[m]
    )
    nt
end


function lines(
    granule::GEDI_Granule{:GEDI02_A};
    tracks = gedi_tracks,
    step = 1,
    bbox::Union{Nothing,Extent} = nothing,
    ground = true,
    canopy = false,
    filtered = true,
)
    nts = HDF5.h5open(granule.url, "r") do file

        ftracks = filter(track -> haskey(file, track), tracks)
        if ground && canopy
            grounds = (Bool(i % 2) for i = 1:length(ftracks)*2)
            ftracks = repeat(collect(ftracks), inner = 2)
        elseif ground || canopy
            grounds = Base.Iterators.repeated(ground, length(ftracks))
        else
            throw(ArgumentError("Choose at least one of `ground` or `canopy`"))
        end
        map(Tuple(zip(ftracks, grounds))) do (track, ground)
            track_df = points(granule, file, track, step, bbox, ground, canopy, filtered)
            line = Line(track_df.longitude, track_df.latitude, Float64.(track_df.height))
            (; geom = line, track = track, strong_beam = track_df.strong_beam[1], granule = id(granule))
        end
    end
    PartitionedTable(nts, granule)
end

"""
    bounds(granule::GEDI_Granule)

Return the bounds of the GEDI granule.

!!! warning

    This opens the .h5 file to read all tracks, so it is very slow.
"""
function bounds(granule::GEDI_Granule)
    min_xs = Inf
    min_ys = Inf
    max_xs = -Inf
    max_ys = -Inf
    HDF5.h5open(granule.url, "r") do file
        for track ∈ gedi_tracks
            if haskey(file, track)
                group = open_group(file, track)
                min_x, max_x = extrema(read_dataset(group, "lon_lowestmode"))
                min_y, max_y = extrema(read_dataset(group, "lat_lowestmode"))
                min_xs = min(min_xs, min_x)
                min_ys = min(min_ys, min_y)
                max_xs = max(max_xs, max_x)
                max_ys = max(max_ys, max_y)
            end
        end
        ntb = (
            min_x = min_xs,
            min_y = min_ys,
            max_x = max_xs,
            max_y = max_ys,
        )
    end
end

# ─── table() defaults ─────────────────────────────────────────────────────────

function default_variables(g::GEDI_Granule{:GEDI02_A})
    [
        Variable(:longitude, "lon_lowestmode", Float64),
        Variable(:latitude, "lat_lowestmode", Float64),
        Variable(:height, "elev_lowestmode", Float32),
        Variable(:height_error, "elevation_bin0_error", Float32),
        Variable(:datetime, "delta_time", Float64, ToDateTimeConst(t_offset)),
        Variable(:intensity, "energy_total", Float32),
        Variable(:sensitivity, "sensitivity", Float32),
        Variable(:surface, "surface_flag", UInt8, ToBool()),
        Variable(:quality, gedi_quality_path(g), UInt8, ToBool()),
        Variable(:nmodes, "num_detectedmodes", UInt8),
        Variable(:sun_angle, "solar_elevation", Float32),
        Variable(:height_reference, "digital_elevation_model", Float32),
    ]
end

"""
    gedi_l2a_canopy_variables(; version::Integer)
    gedi_l2a_canopy_variables(g::GEDI_Granule)

GEDI L2A canopy variables — reads highest return instead of lowest mode. The
`quality` column reads a different flag per product version (see
[`gedi_quality_path`](@ref SpaceAltimetry.gedi_quality_path)), so pass the
product version, as in `gedi_l2a_canopy_variables(version = 3)`, or the granule
`g`, which gives its version.
"""
gedi_l2a_canopy_variables(g::GEDI_Granule) = gedi_l2a_canopy_variables(; version = gedi_version(g))

function gedi_l2a_canopy_variables(; version::Union{Nothing,Integer} = nothing)
    if isnothing(version)
        Base.depwarn(
            "`gedi_l2a_canopy_variables()` without a version is deprecated, pass the product version " *
            "or the granule, as in `gedi_l2a_canopy_variables(version = 3)` or " *
            "`gedi_l2a_canopy_variables(g)`. Without them, it returns the variables of version 2.",
            :gedi_l2a_canopy_variables,
        )
        version = 2
    end
    quality = gedi_quality_path(version)
    [
        Variable(:longitude, "lon_highestreturn", Float64),
        Variable(:latitude, "lat_highestreturn", Float64),
        Variable(:height, "elev_highestreturn", Float32),
        Variable(:height_error, "elevation_bin0_error", Float32),
        Variable(:datetime, "delta_time", Float64, ToDateTimeConst(t_offset)),
        Variable(:intensity, "energy_total", Float32),
        Variable(:sensitivity, "sensitivity", Float32),
        Variable(:surface, "surface_flag", UInt8, ToBool()),
        Variable(:quality, quality, UInt8, ToBool()),
        Variable(:nmodes, "num_detectedmodes", UInt8),
        Variable(:sun_angle, "solar_elevation", Float32),
        Variable(:height_reference, "digital_elevation_model", Float32),
    ]
end

function default_attributes(::GEDI_Granule{:GEDI02_A})
    [
        Attribute(:strong_beam, "description", x -> occursin("Full power", x)),
    ]
end
