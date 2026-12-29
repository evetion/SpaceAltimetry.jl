"""
    points(g::ICESat2_Granule{:ATL03}, tracks=icesat2_tracks; step=1, bbox::Union{Nothing,Extent} = nothing)

!!! warning "Deprecated"
    `points` is deprecated, use [`table`](@ref) instead. See the migration guide.

Retrieve the points for a given ICESat-2 ATL03 (Global Geolocated Photon Data) granule as a list of namedtuples, one for each beam.
The names of the tuples are based on the following fields:

| Column             | Field                         | Description                                           | Units                        |
|:------------------ |:----------------------------- |:----------------------------------------------------- |:---------------------------- |
| `longitude`        | `heights/lon_ph`              | Longitude of photon, WGS84, East=+                    | decimal degrees              |
| `latitude`         | `heights/lat_ph`              | Latitude of photon, WGS84, North=+                    | decimal degrees              |
| `height`           | `heights/h_ph`                | Photon WGS84 Height                                   | m above the WGS 84 ellipsoid |
| `quality`          | `heights/quality_ph`          | Indicates the quality of the associated photon        | 0 = nominal                  |
| `uncertainty`      | `geolocation/sigma_h`         | Estimated height uncertainty                          | m                            |
| `datetime`         | `heights/delta_time`          | + `ancillary_data/atlas_sdp_gps_epoch` + `gps_offset` | date-time                    |
| `confidence`       | `heights/signal_conf_ph`      | Photon Signal Confidence                              | 2=low; 3=med; 4=high         |
| `segment`          | `geolocation/segment_id`      | Along-track segment ID number                         | -                            |
| `track`            | `gt1l` - `gt3r` groups        | -                                                     | -                            |
| `strong_beam`      | `-`                           | "strong" (true) or "weak" (false) laser power         | -                            |
| `sun_angle`        | `geolocation/solar_elevation` | Sun angle                                             | ° above horizon              |
| `detector_id`      | `atlas_spot_number attribute` | -                                                     | -                            |
| `height_reference` | `heights/dem/dem_h`           | Height of the (best available) DEM                    | m above the WGS 84 ellipsoid |

You can combine the output in a `DataFrame` with `reduce(vcat, DataFrame.(points(g)))` if you
want to change the default arguments or `DataFrame(g)` with the default options.
"""
function points(
    granule::ICESat2_Granule{:ATL03};
    tracks = icesat2_tracks,
    step = 1,
    bbox::Union{Nothing,Extent} = nothing,
)
    _points_depwarn()
    nts = HDF5.h5open(granule.url, "r") do file
        t_offset = open_dataset(file, "ancillary_data/atlas_sdp_gps_epoch")[1]::Float64 + gps_offset
        ftracks = filter(track -> haskey(file, track) && haskey(open_group(file, track), "heights"), tracks)
        map(ftracks) do track
            track_nt = points(granule, file, track, t_offset, step, bbox)
            if !isempty(track_nt.height)
                track_nt.height[track_nt.height.==fill_value] .= NaN
            end
            track_nt
        end
    end
    return PartitionedTable(nts, granule)
end

"""
    lines(g::ICESat2_Granule; tracks=icesat2_tracks, step=100, kwargs...)
    lines(g::GEDI_Granule; tracks=gedi_tracks, step=1, kwargs...)

Retrieve the data of a granule as a line geometry per track, instead of
the per-point representation returned by [`points`](@ref). Returns a
`PartitionedTable` with one row per track, each carrying a `geom` column
(a `Line` of the track's `(longitude, latitude, height)` coordinates)
together with a few summary fields (such as `track`, `strong_beam` and a
representative `datetime`).

Use `step` to subsample the vertices that make up each line (the default
keeps every `step`th point), and `tracks` to limit which beams are
included. A `bbox::Extent` keyword restricts the output to a bounding box.
The resulting table integrates with `GeoInterface` and can be written to
any geospatial format via the geometry column.
"""
function lines(
    granule::ICESat2_Granule{:ATL03},
    tracks = icesat2_tracks;
    step = 100,
    bbox::Union{Nothing,Extent} = nothing,
)
    nts = HDF5.h5open(granule.url, "r") do file
        t_offset = open_dataset(file, "ancillary_data/atlas_sdp_gps_epoch")[1]::Float64 + gps_offset

        ftracks = filter(track -> haskey(file, track) && haskey(open_group(file, track), "heights"), tracks)
        map(ftracks) do track
            track_df = points(granule, file, track, t_offset, step, bbox)
            line = Line(track_df.longitude, track_df.latitude, Float64.(track_df.height))
            i = div(length(track_df.datetime), 2) + 1
            (;
                geom = line,
                sun_angle = Float64(track_df.sun_angle[i]),
                track = track,
                strong_beam = track_df.strong_beam[i],
                t = track_df.datetime[i],
                granule = id(granule),
            )
        end
    end
    PartitionedTable(nts, granule)
end

function points(
    ::ICESat2_Granule{:ATL03},
    file::HDF5.H5DataStore,
    track::AbstractString,
    t_offset::Float64,
    step = 1,
    bbox::Union{Nothing,Extent} = nothing,
)

    group = open_group(file, track)
    if !isnothing(bbox)
        x = read_dataset(group, "heights/lon_ph")::Vector{Float64}
        y = read_dataset(group, "heights/lat_ph")::Vector{Float64}

        # find index of points inside of bbox
        ind = (x .> bbox.X[1]) .& (y .> bbox.Y[1]) .& (x .< bbox.X[2]) .& (y .< bbox.Y[2])
        start = findfirst(ind)
        stop = findlast(ind)

        if isnothing(start)
            @warn "no data found within bbox of track $track in $(file.filename)"
            spot_number = read_attribute(group, "atlas_spot_number")::String
            atlas_beam_type = read_attribute(group, "atlas_beam_type")::String

            nt = (
                longitude = Float64[],
                latitude = Float64[],
                height = Float32[],
                quality = Int8[],
                uncertainty = Float32[],
                datetime = Dates.DateTime[],
                confidence = Int8[],
                segment = Int32[],
                track = Fill(track, 0),
                strong_beam = Fill(atlas_beam_type == "strong", 0),
                sun_angle = Float32[],
                detector_id = Fill(parse(Int8, spot_number), 0),
                height_reference = Float32[],
            )
            return nt
        end

        # only include x and y data within bbox
        x = x[start:step:stop]
        y = y[start:step:stop]
    else
        start = 1
        stop = length(open_dataset(group, "heights/lon_ph"))
        x = open_dataset(group, "heights/lon_ph")[start:step:stop]::Vector{Float64}
        y = open_dataset(group, "heights/lat_ph")[start:step:stop]::Vector{Float64}
    end

    height = open_dataset(group, "heights/h_ph")[start:step:stop]::Vector{Float32}
    datetime = open_dataset(group, "heights/delta_time")[start:step:stop]::Vector{Float64}

    # NOT SURE WHY ONLY THE FIRST CONFIDENCE FLAG WAS CHOSEN.. MIGHT NEED TO REVISIT
    signal_confidence = open_dataset(group, "heights/signal_conf_ph")[1, start:step:stop]::Vector{Int8}
    quality = open_dataset(group, "heights/quality_ph")[start:step:stop]::Vector{Int8}

    # Mapping between segment and photon
    seg_cnt = read(open_dataset(group, "geolocation/segment_ph_cnt"))::Vector{Int32}
    ph_ind = count2index(seg_cnt)
    ph_ind = ph_ind[start:step:stop]

    # extract data posted at segment frequency and map to photon frequency
    segment = read(open_dataset(group, "geolocation/segment_id"))[ph_ind]::Vector{Int32}
    # segment = segment[ph_ind]

    sun_angle = read(open_dataset(group, "geolocation/solar_elevation"))[ph_ind]::Vector{Float32}
    # sun_angle = sun_angle[ph_ind]

    uncertainty = read(open_dataset(group, "geolocation/sigma_h"))[ph_ind]::Vector{Float32}
    # uncertainty = uncertainty[ph_ind]

    height_ref = read(open_dataset(group, "geophys_corr/dem_h"))[ph_ind]::Vector{Float32}
    # height_ref = height_ref[ph_ind]

    # extract attributes
    spot_number = read_attribute(group, "atlas_spot_number")::String
    atlas_beam_type = read_attribute(group, "atlas_beam_type")::String

    # convert from unix time to julia date time
    datetime = unix2datetime.(datetime .+ t_offset)

    nt = (
        longitude = x,
        latitude = y,
        height = height,
        quality = quality,
        uncertainty = uncertainty,
        datetime = datetime,
        confidence = signal_confidence,
        segment = segment,
        track = Fill(track, length(datetime)),
        strong_beam = Fill(atlas_beam_type == "strong", length(datetime)),
        sun_angle = sun_angle,
        detector_id = Fill(parse(Int8, spot_number), length(datetime)),
        height_reference = height_ref,
    )
    return nt
end


"""
    classify(granule::ICESat2_Granule{:ATL03}, atl08::Union{ICESat2_Granule{:ATL08},Nothing} = nothing, tracks = icesat2_tracks)

!!! warning "Deprecated"
    `classify` is deprecated, use `table(granule) |> ICESat2.Classify(atl08)` instead.
    See [`ICESat2.Classify`](@ref) and the migration guide.

Like [`points(::ICESat2_Granule{:ATL03})`](@ref) but with the classification from the ATL08 dataset.
If an ATL08 granule is not provided, we try to find it based on the ATL03 name using [`convert`](@ref SpaceAltimetry.Base.convert).
"""
function classify(
    granule::ICESat2_Granule{:ATL03},
    atl08::Union{ICESat2_Granule{:ATL08},Nothing} = nothing;
    tracks = icesat2_tracks,
)
    Base.depwarn(
        "`classify(g, atl08)` is deprecated, use `table(g) |> ICESat2.Classify(atl08)` instead. " *
        "See the migration guide.",
        :classify,
    )
    if isnothing(atl08)
        atl08 = convert(:ATL08, granule)
    end

    nts = HDF5.h5open(granule.url, "r") do file
        HDF5.h5open(atl08.url, "r") do atl08_file
            t_offset = open_dataset(file, "ancillary_data/atlas_sdp_gps_epoch")[1]::Float64 + gps_offset

            atl03_tracks = filter(track -> haskey(file, track) && haskey(open_group(file, track), "heights"), tracks)
            ftracks = filter(
                track -> haskey(atl08_file, track) && haskey(open_group(atl08_file, track), "signal_photons"),
                atl03_tracks,
            )
            missing_tracks = filter(track -> !in(track, ftracks), atl03_tracks)
            if !isempty(missing_tracks)
                @warn "Omitting ATL03 tracks without ATL08 signal photon classifications: $(join(missing_tracks, ", "))."
            end

            map(ftracks) do track
                track_df = points(granule, file, track, t_offset)
                mapping = atl03_mapping(atl08_file, track)
                class = CategoricalArray{String,1,Int8}(fill("unclassified", length(track_df.longitude)))
                assign_classes!(class, track_df.segment, mapping, flag -> classification[flag+1])
                merge(track_df, (classification = class,))
            end
        end
    end
    PartitionedTable(nts, granule)
end


function create_mapping(dfsegment, unique_segments)
    index_map = Dict{Int64,Int64}()
    for unique_segment in unique_segments
        pos = searchsortedfirst(dfsegment, unique_segment)
        if (pos <= length(dfsegment)) && (dfsegment[pos] == unique_segment)
            index_map[unique_segment] = pos
        end
    end
    index_map
end

# Set `classes[row] = decode(flag)` for each photon that ATL08 classified. `segment` is
# the segment of each photon of a full ATL03 track, in order, and `mapping` the
# `atl03_mapping` of that track. ATL08 gives a photon by its segment, and by its index
# (1-based) from the first photon of that segment.
function assign_classes!(classes, segment, mapping, decode)
    index_map = create_mapping(segment, unique(mapping.segment))
    for i in eachindex(mapping.segment)
        index = get(index_map, mapping.segment[i], nothing)
        isnothing(index) && continue
        classes[index+mapping.index[i]-1] = decode(mapping.classification[i])
    end
    return classes
end

_inputs(::ICESat2.Classify, g::ICESat2_Granule{:ATL03}) = [_var(g, :segment)]
_output_names(::ICESat2.Classify) = (:classification,)

# A join comes first in the pipe, so `cols` has all photons of the track
function _join(op::ICESat2.Classify, cols, source::GranuleSource)
    atl08 = isnothing(op.atl08) ? convert(:ATL08, source.granule) : op.atl08
    group = "$(source.track)/signal_photons"
    classes = Vector{Union{Missing,String}}(missing, length(cols.segment))
    labels = HDF5.h5open(atl08.url, "r") do file
        if !haskey(file, group)
            @warn "The ATL08 granule $(atl08.id) has no classes for track $(source.track), so its classification is missing."
            return String[]
        end
        dataset = open_dataset(file, "$group/classed_pc_flag")
        meanings = String.(split(read_attribute(dataset, "flag_meanings")))
        meaning = Dict(zip(read_attribute(dataset, "flag_values"), meanings))
        assign_classes!(classes, cols.segment, atl03_mapping(file, source.track), flag -> meaning[flag])
        return meanings
    end
    return (; classification = categorical(classes; levels = labels))
end

# The classification column has the metadata of `classed_pc_flag`, from a track with classes
function _colmetadata!(meta, op::ICESat2.Classify, source)
    atl08 = isnothing(op.atl08) ? convert(:ATL08, _opgranule(source)) : op.atl08
    meta[:classification] = HDF5.h5open(atl08.url, "r") do file
        for part in Tables.partitions(source)
            path = "$(getfield(part, :f).track)/signal_photons/classed_pc_flag"
            haskey(file, path) || continue
            return DataAPI.colmetadata(H5Tables.H5Table(file; vars = [:classification => path]), :classification)
        end
        return Dict{String,Any}()
    end
    return meta
end

"""
    count2index(counts)

Fast map between (segment) counts and (photon) indices.

```jldoctest
SL.count2index(Int32[1, 2, 0, 5])

# output

8-element Vector{Int32}:
 1
 2
 2
 4
 4
 4
 4
 4
```
"""
function count2index(counts)
    c = fill(zero(eltype(counts)), sum(counts))
    ref = 1
    for i in eachindex(counts)
        count = counts[i]
        c[ref:ref+count-1] .= i
        ref += count
    end
    c
end

# ─── table() defaults ─────────────────────────────────────────────────────────

expand_dims(::ICESat2_Granule{:ATL03}) = "geolocation/segment_ph_cnt"

function default_variables(::ICESat2_Granule{:ATL03})
    expand = ExpandDims("geolocation/segment_ph_cnt")
    [
        Variable(:longitude, "heights/lon_ph", Float64),
        Variable(:latitude, "heights/lat_ph", Float64),
        Variable(:height, "heights/h_ph", Float32),
        Variable(:quality, "heights/quality_ph", Int8),
        Variable(:datetime, "heights/delta_time", Float64,
            ToDateTime("/ancillary_data/atlas_sdp_gps_epoch", gps_offset)),
        Variable(:confidence, "heights/signal_conf_ph", Int8, SliceRow(1)),
        Variable(:uncertainty, "geolocation/sigma_h", Float32, expand),
        Variable(:segment, "geolocation/segment_id", Int32, expand),
        Variable(:sun_angle, "geolocation/solar_elevation", Float32, expand),
        Variable(:height_reference, "geophys_corr/dem_h", Float32, expand),
    ]
end

function default_attributes(::ICESat2_Granule{:ATL03})
    [
        Attribute(:detector_id, "atlas_spot_number", x -> parse(Int8, x)),
        Attribute(:strong_beam, "atlas_beam_type", x -> x == "strong"),
    ]
end
