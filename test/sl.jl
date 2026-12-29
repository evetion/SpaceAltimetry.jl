function write_atl03_spatial_subset(source, target, tracks, segment_limits)
    h5open(source, "r") do input
        h5open(target, "w") do output
            ancillary = create_group(output, "ancillary_data")
            write(ancillary, "atlas_sdp_gps_epoch", read(input, "ancillary_data/atlas_sdp_gps_epoch"))

            for track in tracks
                input_track = input[track]
                segment_ids = read(input, "$track/geolocation/segment_id")
                segment_counts = read(input, "$track/geolocation/segment_ph_cnt")
                segment_indices = findall(id -> segment_limits[1] <= id <= segment_limits[2], segment_ids)
                segment_range = first(segment_indices):last(segment_indices)
                photon_start = Int(sum(segment_counts[1:first(segment_range)-1])) + 1
                photon_stop = Int(sum(segment_counts[1:last(segment_range)]))
                photon_range = photon_start:photon_stop

                output_track = create_group(output, track)
                write_attribute(output_track, "atlas_spot_number", read_attribute(input_track, "atlas_spot_number"))
                write_attribute(output_track, "atlas_beam_type", read_attribute(input_track, "atlas_beam_type"))

                heights = create_group(output_track, "heights")
                for name in ("lon_ph", "lat_ph", "h_ph", "delta_time", "quality_ph")
                    write(heights, name, input["$track/heights/$name"][photon_range])
                end
                write(heights, "signal_conf_ph", input["$track/heights/signal_conf_ph"][:, photon_range])

                geolocation = create_group(output_track, "geolocation")
                for name in ("segment_id", "segment_ph_cnt", "solar_elevation", "sigma_h")
                    write(geolocation, name, input["$track/geolocation/$name"][segment_range])
                end

                geophys_corr = create_group(output_track, "geophys_corr")
                write(geophys_corr, "dem_h", input["$track/geophys_corr/dem_h"][segment_range])
            end
        end
    end
end

function write_atl08_spatial_subset(source, target, tracks, mapped_track, segment_limits)
    h5open(source, "r") do input
        h5open(target, "w") do output
            for track in tracks
                output_track = create_group(output, track)
                track == mapped_track || continue

                segment_ids = read(input, "$track/signal_photons/ph_segment_id")
                mapping_indices = findall(id -> segment_limits[1] <= id <= segment_limits[2], segment_ids)
                mapping_range = first(mapping_indices):last(mapping_indices)
                signal_photons = create_group(output_track, "signal_photons")
                for name in ("classed_pc_flag", "classed_pc_indx", "ph_segment_id")
                    write(signal_photons, name, input["$track/signal_photons/$name"][mapping_range])
                end
                # The names of the classes
                flag = input["$track/signal_photons/classed_pc_flag"]
                for name in ("flag_meanings", "flag_values")
                    write_attribute(signal_photons["classed_pc_flag"], name, read_attribute(flag, name))
                end
            end
        end
    end
end

@testset "doctests" begin
    DocMeta.setdocmeta!(
        SpaceAltimetry,
        :DocTestSetup,
        :(import SpaceAltimetry as SL);
        recursive = true,
    )
    doctest(SpaceAltimetry)
end

@testset "utils" begin
    @test SL.track_power(0, "gt1l") == "strong"
    @test SL.track_power(0, "gt1r") == "weak"
    @test SL.track_power(1, "gt1l") == "weak"
    @test SL.track_power(1, "gt1r") == "strong"
    @test SL.track_power(2, "gt1l") == "transit"
    @test SL.track_power(2, "gt1r") == "transit"
end

@testset "search" begin
    bbox = (min_x = 4.0, min_y = 40.0, max_x = 5.0, max_y = 50.0)
    ex = convert(Extent, bbox)

    @test length(search(:ICESat, :GLAH06, extent = ex)) > 0
    @test length(search(:ICESat, :GLAH14, extent = ex)) > 0
    @test length(search(:ICESat2, :ATL03, extent = ex)) > 0
    @test length(search(:ICESat2, :ATL06, extent = ex)) > 0
    @test length(search(:ICESat2, :ATL08, extent = ex)) > 0
    granules = search(:GEDI, :GEDI02_A, extent = ex)
    @test length(granules) > 0
    @test length(granules[1].polygons) > 0

    id = "GEDI02_A_2023003040347_O22988_03_T06105_02_003_02_V002.h5"
    @test length(search(:GEDI, :GEDI02_A; version = 2, id = id)) == 1
    # version 3 producer ids keep the extension in CMR; both spellings work
    id3 = "GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003"
    g3s = search(:GEDI, :GEDI02_A; version = 3, id = id3)
    @test length(g3s) == 1
    @test length(search(:GEDI, :GEDI02_A; version = 3, id = id3 * ".h5")) == 1
    @test SL.info(g3s[1]).version == 3

    @test_throws ArgumentError search(:ICESat2, :GLAH14)
    @test_throws ArgumentError search(:Foo, :GLAH14)

    # Time
    @test length(SpaceAltimetry.search(:ICESat2, :ATL08, after = DateTime(2019, 12, 12), before = DateTime(2019, 12, 13))) == 161
    @test length(SpaceAltimetry.search(:ICESat2, :ATL08, before = DateTime(2017, 12, 12))) == 0
    @test length(SpaceAltimetry.search(:ICESat2, :ATL08, after = now())) == 0
    @test_throws ErrorException SpaceAltimetry.search(:ICESat2, :ATL08, after = now() - Month(47), before = now() - Month(48))

    # More granules than fit on one page
    kw = (short_name = "ATL08", after = DateTime(2019, 12, 12), before = DateTime(2019, 12, 13))
    @test length(SpaceAltimetry.earthdata_search(; kw..., page_size = 50)) == length(SpaceAltimetry.earthdata_search(; kw...)) > 50
end

@testset "download" begin
    if "EARTHDATA_USER" in keys(ENV)
        @info "Setting up Earthdata credentials for Github Actions"
        SpaceAltimetry.netrc!(
            get(ENV, "EARTHDATA_USER", ""),
            get(ENV, "EARTHDATA_PW", ""),
        )
    end
    granules = search(:ICESat, :GLAH06, extent = convert(Extent, (min_x = 4.0, min_y = 40.0, max_x = 5.0, max_y = 50.0)))
    g = granules[1]

    try
        SL.download!(g)
        @test isfile(g)
    catch e
        if e isa Downloads.RequestError
            @error "Could not download granule due to network error(s)"
        else
            rethrow(e)
        end
    end
    rm(g)

    # Test download! with nested directories that don't exist
    try
        nested_dir = joinpath(tempdir(), "test_SpaceAltimetry/nested/path")
        g2 = copy(granules[2])
        SL.download!(g2, nested_dir)
        @test isfile(g2)
        @test isdir(nested_dir)
        rm(g2)
        rm(joinpath(tempdir(), "test_SpaceAltimetry"); recursive = true)
    catch e
        if e isa Downloads.RequestError
            @error "Could not download granule due to network error(s)"
        else
            rethrow(e)
        end
    end

    # Test download! with path that needs normalization
    try
        unnormalized_path = joinpath(tempdir(), "test_SpaceAltimetry2", ".", "subdir", "..", "final")
        g3 = copy(granules[3])
        SL.download!(g3, unnormalized_path)
        @test isfile(g3)
        # The file should be in the normalized path
        expected_path = normpath(unnormalized_path)
        @test isdir(expected_path)
        @test g3.url == joinpath(expected_path, g3.id)
        rm(g3)
        rm(joinpath(tempdir(), "test_SpaceAltimetry2"); recursive = true)
    catch e
        if e isa Downloads.RequestError
            @error "Could not download granule due to network error(s)"
        else
            rethrow(e)
        end
    end

    # Test syncing of granules
    sync(["data/"], after = now(), extent = convert(Extent, (min_x = 4.0, min_y = 40.0, max_x = 5.0, max_y = 50.0)))
    sync(:GLAH14, "data/", after = now(), extent = convert(Extent, (min_x = 4.0, min_y = 40.0, max_x = 5.0, max_y = 50.0)))

    # This only works on us-west-2 region in AWS
    # granules = search(:ICESat2, :ATL08, bbox = convert(Extent, (min_x = 4.0, min_y = 40.0, max_x = 5.0, max_y = 50.0)), s3 = true)
    # g = granules[1]
    # SL.download!(g)
    # @test isfile(g)
    # rm(g)
end

@testset "granules" begin
    og = SL.granule(GLAH06_fn)
    g = SL.granule(GLAH06_fn)
    @test og == g

    ogs = SL.granules("data")
    gs = SL.granules("data")
    @test ogs == gs
    @test length(gs) == 10  # 8 test granules, plus ATL03 and ATL08 version 6
    copies = copy.(gs)

    # Set different path, but same id
    og.url = "data"
    @test !(og === g)
    @test isequal(og, g)
    @test hash(og) == hash(g)

    fgs = SL.in_bbox(gs, (min_x = 4.0, min_y = 40.0, max_x = 5.0, max_y = 50.0))
    @test length(fgs) == 2
    SL.bounds.(fgs)
end

@testset "GLAH06" begin
    g = SL.granule(GLAH06_fn)

    bbox = convert(Extent, (min_x = 131.0, min_y = -40, max_x = 132, max_y = -30))
    points = SL.points(g; bbox = bbox)
    @test points isa SL.AbstractTable
    @test length(points.latitude) == 287
    @test points.quality[1] == true

    points = SL.points(g; step = 4, bbox = bbox)
    @test length(points.longitude) == 74

    df = DataFrame(SL.points(g))
    dff = DataFrame(g)
    @test isequal(df, dff)

    points = SL.points(g)
    epoints = SL.points(g, ; bbox = empty_extent)
    @test typeof(points) == typeof(epoints)
end

@testset "GLAH14" begin
    g = SL.granule(GLAH14_fn)

    points = SL.points(g)
    @test points isa SL.AbstractTable
    @test length(points) == 11

    bbox = convert(Extent, (min_x = -20.0, min_y = -85, max_x = -2, max_y = 20))
    fpoints = SL.points(g; bbox = bbox)
    @test length(fpoints.latitude) == 375791
    @test typeof(fpoints.gain[1010]) == Int32

    fpoints = SL.points(g; step = 400, bbox = bbox)
    @test length(fpoints.longitude) == 934

    df = DataFrame(points)
    dff = DataFrame(g)
    @test isequal(df, dff)


    points = SL.points(g)
    epoints = SL.points(g, ; bbox = empty_extent)
    @test typeof(points) == typeof(epoints)
end

@testset "ATL03" begin
    g = SL.granule(ATL03_fn)
    g8 = SL.granule(ATL08_fn)

    points = SL.points(g)
    @test points isa SL.AbstractTable
    @test length(points) == 6
    @test points[1].strong_beam[1] == true
    @test points[1].track[1] == "gt1l"
    @test points[end].strong_beam[1] == false
    @test points[end].track[1] == "gt3r"

    bbox = convert(Extent, (min_x = 174.0, min_y = -50.0, max_x = 176.0, max_y = -30.0))
    fpoints = SL.points(g, step = 1, bbox = bbox)
    @test length(fpoints) == 6
    @test length(fpoints[1].longitude) == 1158412

    df = reduce(vcat, DataFrame.(points))
    dff = DataFrame(g)
    @test isequal(df, dff)

    lines = SL.lines(g, step = 1000)
    @test length(lines) == 6

    c = SL.classify(g)
    df = reduce(vcat, DataFrame.(c))
    @test df.classification isa CategoricalVector{String,Int8}
    SL.materialize!(df)
    @test df.classification isa Vector{String}

    mktempdir() do dir
        atl03_subset = joinpath(dir, replace(basename(ATL03_fn), ".h5" => "_subsetted.h5"))
        atl08_subset = joinpath(dir, replace(basename(ATL08_fn), ".h5" => "_subsetted.h5"))
        tracks = ("gt1r", "gt2r", "gt3r")
        mapped_track = "gt3r"
        segment_limits = h5open(ATL03_fn, "r") do atl03
            h5open(ATL08_fn, "r") do atl08
                common_segments = intersect(
                    read(atl03, "gt1r/geolocation/segment_id"),
                    read(atl03, "gt2r/geolocation/segment_id"),
                    read(atl03, "gt3r/geolocation/segment_id"),
                    read(atl08, "$mapped_track/signal_photons/ph_segment_id"),
                )
                first_segment = common_segments[cld(length(common_segments), 2)]
                (first_segment, first_segment + 20)
            end
        end

        write_atl03_spatial_subset(ATL03_fn, atl03_subset, tracks, segment_limits)
        write_atl08_spatial_subset(ATL08_fn, atl08_subset, tracks, mapped_track, segment_limits)

        subset = SL.granule(atl03_subset)
        @test SL.info(subset) == SL.info(g)
        source_length = h5open(ATL03_fn, "r") do file
            length(file["$mapped_track/heights/lon_ph"])
        end
        subset_length = h5open(atl03_subset, "r") do file
            length(file["$mapped_track/heights/lon_ph"])
        end
        mapping_length = h5open(atl08_subset, "r") do file
            length(file["$mapped_track/signal_photons/ph_segment_id"])
        end
        @test mapping_length < subset_length < source_length

        full_track = only(SL.classify(g, g8; tracks = (mapped_track,)))
        expected_mask = segment_limits[1] .<= full_track.segment .<= segment_limits[2]
        expected_classification = full_track.classification[expected_mask]

        classified = @test_logs (:warn, r"gt1r, gt2r") match_mode = :any SL.classify(subset; tracks)
        @test length(classified) == 1
        @test only(classified).track[1] == mapped_track
        @test only(classified).classification == expected_classification

        # `ICESat2.Classify` keeps the tracks without ATL08 classes, with `missing` classes
        subset_table = SL.table(subset; tracks)
        parts = @test_logs (:warn, r"gt1r") (:warn, r"gt2r") collect(subset_table |> ICESat2.Classify())
        @test all(ismissing, parts[1].classification)
        @test all(ismissing, parts[2].classification)
        mapped = SL.table(g; tracks = [mapped_track]) |> ICESat2.Classify(g8) |> DataFrame
        in_subset = segment_limits[1] .<= mapped.segment .<= segment_limits[2]
        @test isequal(parts[3].classification, mapped.classification[in_subset])
        @test nrow(DataFrame(parts)) == sum(length(p.classification) for p in parts)
        # The metadata comes from a track with classes
        @test DataAPI.colmetadata(subset_table |> ICESat2.Classify(), :classification, "flag_meanings") ==
              "noise ground canopy top_of_canopy"
        close(subset_table)

        # A `DataFrame` of the result does not change the result, also when a track
        # with classes comes before a track without classes
        reordered = SL.table(subset; tracks = [mapped_track, "gt1r"])
        parts = @test_logs (:warn, r"gt1r") collect(reordered |> ICESat2.Classify())
        lengths = [length(p.classification) for p in parts]
        @test nrow(DataFrame(parts)) == sum(lengths)
        @test nrow(DataFrame(parts)) == sum(lengths)
        @test [length(p.classification) for p in parts] == lengths
        close(reordered)
    end

    points = SL.points(g)
    epoints = SL.points(g, ; bbox = empty_extent)
    @test typeof(points) == typeof(epoints)
end

@testset "ATL06" begin
    g6 = SL.granule(ATL06_fn)
    points = SL.points(g6)
    @test points isa SL.AbstractTable
    fpoints = SL.points(g6, step = 1000)
    @test length(points) == 6
    @test length(fpoints) == 6
    @test length(points[1].height) == 34570
    @test length(fpoints[1].height) == 35

    df = reduce(vcat, DataFrame.(points))
    @test minimum(df.datetime) == Dates.DateTime("2022-04-04T10:43:41.628")
    @test all(in.(df.detector_id, Ref(1:6)))

    df = reduce(vcat, DataFrame.(points))
    dff = DataFrame(g6)
    @test isequal(df, dff)

    points = SL.points(g6)
    epoints = SL.points(g6, ; bbox = empty_extent)
    @test typeof(points) == typeof(epoints)
end

@testset "ATL08" begin
    g = SL.granule(ATL08_fn)

    fpoints = SL.points(g, step = 1000)
    @test length(fpoints) == 6
    points = SL.points(g, step = 1)
    @test points isa SL.AbstractTable
    @test length(points) == 6
    @test length(points[1].longitude) == 960
    @test points[1].longitude[356] ≈ 175.73029f0

    df = reduce(vcat, DataFrame.(points))  # test that empty tracks can be catted
    dff = DataFrame(g)
    @test isequal(df, dff)

    lines = SL.lines(g, step = 1000)
    @test length(lines) == 6

    # Test partially intersecting bbox, resulting in at least 1 emtpy track
    bbox = convert(Extent, (min_x = 175.0, min_y = -50.0, max_x = 175.5, max_y = -30.0))
    points = SL.points(g, step = 1, bbox = bbox)
    @test length(points) == 6
    @test length(points[2].longitude) == 0
    @test length(points[1].longitude) == 50
    @test points[1].longitude[45] ≈ 175.22853f0

    ps = SL.points(g; highres = true)
    @test length(ps[1].longitude) == (960 * 5)

    points = SL.points(g)
    epoints = SL.points(g, ; bbox = empty_extent)
    @test typeof(points) == typeof(epoints)
end

@testset "ATL12" begin
    g12 = SL.granule(ATL12_fn)

    points = SL.points(g12)
    @test points isa SL.AbstractTable
    @test length(points) == 6

    df = reduce(vcat, DataFrame.(points))
    dff = DataFrame(g12)
    @test isequal(df, dff)
end

@testset "L2A" begin
    gg = SL.granule(GEDI02_fn)

    points = SL.points(gg, step = 1000)
    @test points isa SL.AbstractTable
    @test length(points) == 8
    @test points[2].strong_beam[1] == false
    @test points[4].strong_beam[1] == false
    @test points[4].track[1] == "BEAM0011"
    @test points[5].track[1] == "BEAM0101"
    @test points[5].strong_beam[1] == true
    @test points[end].strong_beam[1] == true

    points = SL.points(gg, step = 10, canopy = true)
    @test length(points[1].longitude) == 1760
    @test length(points) == 16

    lines = SL.lines(gg, step = 1000)
    @test length(lines) == 8

    bbox = convert(Extent, (min_x = 160.0, min_y = -46.0, max_x = 170.0, max_y = -38.0))
    points = SL.points(gg; step = 10, bbox = bbox, canopy = true)
    @test length(points[1].longitude) == 1166
    @test length(points[6].latitude) == 1168
    @test length(points) == 16

    df = reduce(vcat, DataFrame.(SL.points(gg)))
    dff = DataFrame(gg)
    @test isequal(df, dff)

    points = SL.points(gg)
    epoints = SL.points(gg, ; bbox = empty_extent)
    @test typeof(points) == typeof(epoints)
end

@testset "Geometry" begin
    @testset "Shift" begin
        n = 100
        for (d, angle, x, y) in zip(
            rand(rng, 0:1000, n),
            rand(rng, 1:360, n),
            rand(rng, -180:180, n),
            rand(-90:90, n),
        )
            o = (x, y)
            p = SL.shift(o..., angle, d)
            @test isapprox(Haversine()(o, p), d; rtol = 0.001 * d)
        end
    end

    @testset "Angle" begin
        g = SL.granule(ATL08_fn)
        @test isapprox(SL.track_angle(g, 0), -1.992, atol = 1e-3)
        @test isapprox(SL.track_angle(g, 88), -90.0, atol = 1e-3)

        gg = SL.granule(GEDI02_fn)
        @test isapprox(SL.track_angle(gg, 0), 38.249, atol = 1e-3)
        @test isapprox(SL.track_angle(gg, 51.6443), 86.075, atol = 1e-3)
    end
end

@testset "Geoid" begin
    @testset "to_egm2008!" begin
        # DataFrame
        df = DataFrame(longitude = [1.0], latitude = [2.0], height = [0.0])
        SL.to_egm2008!(df)
        @test df.height[1] ≈ -17.0154953
        # CRS metadata stamped after projection
        @test DataAPI.metadata(df, "GEOINTERFACE:crs") == GeoFormatTypes.EPSG(4326, 3855)

        # Re-running on a table already in EGM2008 must be a no-op
        df2 = DataFrame(longitude = [1.0], latitude = [2.0], height = [0.0])
        DataAPI.metadata!(df2, "GEOINTERFACE:crs", GeoFormatTypes.EPSG(4326, 3855); style = :default)
        h_before = df2.height[1]
        SL.to_egm2008!(df2)
        @test df2.height[1] == h_before  # not double-projected

        # NamedTuple (no metadata support → projects unconditionally)
        nt = (; longitude = [1.0], latitude = [2.0], height = [0.0])
        r = SL.to_egm2008!(nt)
        @test r.height[1] ≈ -17.0154953
        @test nt.height[1] ≈ -17.0154953  # mutated in place

        nt2 = (; longitude = [1.0], latitude = [2.0], height = [0.0])
        r2 = SL.to_egm2008(nt2)
        @test r2.height[1] ≈ -17.0154953
        @test nt2.height[1] == 0.0  # non-mutating wrapper must not mutate input

        # SpaceAltimetry.Table
        g = SL.granule(GLAH06_fn)
        t = SL.points(g)
        h_before = t.height[1]
        SL.to_egm2008!(t)
        @test t.height[1] != h_before

        # H5Table (non-mutating: H5Table is read-only, returns fresh Table)
        ht = SL.table(g)
        r = SL.to_egm2008(ht)
        @test r isa SL.Table
        @test hasproperty(r, :height)

        # PartitionedH5Table (non-mutating: returns fresh PartitionedTable)
        g8 = SL.granule(ATL08_fn)
        pt = SL.table(g8)
        r = SL.to_egm2008(pt)
        @test r isa SL.PartitionedTable
        @test hasproperty(r, :height)
    end

    @testset "topex_to_wgs84!" begin
        # DataFrame
        df = DataFrame(longitude = [131.0], latitude = [-35.0], height = [100.0], height_reference = [50.0])
        SL.topex_to_wgs84!(df)
        @test df.height[1] ≈ 99.3 atol = 0.1
        @test df.height_reference[1] ≈ 49.3 atol = 0.1
        # CRS metadata stamped after projection
        @test DataAPI.metadata(df, "GEOINTERFACE:crs") == GeoFormatTypes.EPSG(4979)

        # Re-running on a table already in WGS84 must be a no-op
        df2 = DataFrame(longitude = [131.0], latitude = [-35.0], height = [100.0])
        DataAPI.metadata!(df2, "GEOINTERFACE:crs", GeoFormatTypes.EPSG(4979); style = :default)
        h_before = df2.height[1]
        SL.topex_to_wgs84!(df2)
        @test df2.height[1] == h_before  # not double-projected

        # Already-in-EGM2008 also blocks topex_to_wgs84! (would corrupt heights)
        df3 = DataFrame(longitude = [131.0], latitude = [-35.0], height = [100.0])
        DataAPI.metadata!(df3, "GEOINTERFACE:crs", GeoFormatTypes.EPSG(4326, 3855); style = :default)
        h_before = df3.height[1]
        SL.topex_to_wgs84!(df3)
        @test df3.height[1] == h_before

        # NamedTuple
        nt = (; longitude = [131.0], latitude = [-35.0], height = [100.0])
        r = SL.topex_to_wgs84!(nt)
        @test r.height[1] ≈ 99.3 atol = 0.1

        nt2 = (; longitude = [131.0], latitude = [-35.0], height = [100.0])
        r2 = SL.topex_to_wgs84(nt2)
        @test r2.height[1] ≈ 99.3 atol = 0.1
        @test nt2.height[1] == 100.0  # non-mutating wrapper must not mutate input

        # SpaceAltimetry.Table (from points, has height_reference)
        g = SL.granule(GLAH06_fn)
        t = SL.points(g)
        h_before = copy(t.height[1:3])
        SL.topex_to_wgs84!(t)
        @test all(t.height[1:3] .!= h_before)

        # H5Table (non-mutating)
        ht = SL.table(g)
        r = SL.topex_to_wgs84(ht)
        @test r isa SL.Table
        @test hasproperty(r, :height)
    end

    @testset "icesat_saturation_correct!" begin
        # Contract: input is real or missing (post-table()). NaN is not expected.
        # DataFrame with Union{Missing,Float64} columns
        df = DataFrame(
            height = Union{Missing,Float64}[100.0, 200.0, missing],
            saturation_correction = Union{Missing,Float64}[1.0, missing, 0.5],
        )
        SL.icesat_saturation_correct!(df)
        @test df.height[1] ≈ 101.0
        @test df.height[2] ≈ 200.0          # missing correction → unchanged
        @test ismissing(df.height[3])       # missing height stays missing

        # NamedTuple with Missing (simulates collected H5Table)
        nt = (; height = Union{Missing,Float64}[10.0, missing, 30.0],
            saturation_correction = Union{Missing,Float64}[0.5, 1.0, missing])
        SL.icesat_saturation_correct!(nt)
        @test nt.height[1] ≈ 10.5
        @test ismissing(nt.height[2])       # missing height stays missing
        @test nt.height[3] ≈ 30.0           # missing correction → unchanged

        nt2 = (; height = Union{Missing,Float64}[10.0, missing, 30.0],
            saturation_correction = Union{Missing,Float64}[0.5, 1.0, missing])
        r2 = SL.icesat_saturation_correct(nt2)
        @test r2.height[1] ≈ 10.5
        @test nt2.height[1] ≈ 10.0          # non-mutating wrapper must not mutate input

        # H5Table (non-mutating)
        g = SL.granule(GLAH06_fn)
        ht = SL.table(g)
        r = SL.icesat_saturation_correct(ht)
        @test r isa SL.Table
        @test hasproperty(r, :height)
    end

    @testset "icesat_quality" begin
        # DataFrame
        df = DataFrame(
            elev_use_flg = Int8[0, 1, 0, 0],
            sigma_att_flg = Int8[0, 0, 1, 0],
            i_numPk = Int32[1, 1, 1, 2],
            saturation_correction = [0.0, 0.0, 0.0, 0.0],
        )
        q = SL.icesat_quality(df)
        @test q == BitVector([1, 0, 0, 0])

        # NamedTuple
        nt = (;
            elev_use_flg = Int8[0, 0],
            sigma_att_flg = Int8[0, 0],
            i_numPk = Int32[1, 1],
            saturation_correction = [0.0, 4.0],
        )
        q = SL.icesat_quality(nt)
        @test q == BitVector([1, 0])

        # SpaceAltimetry.Table (GLAH06 has the quality columns)
        g = SL.granule(GLAH06_fn)
        t = SL.points(g)
        @test hasproperty(t, :height)
        # points() already computes quality as a column, but we can
        # also call icesat_quality on a Table that has the raw columns
        # Build a Table-like NamedTuple with the raw columns from the file
        ht = SL.table(g)
        # H5Table (collect dispatch)
        q = SL.icesat_quality(ht)
        @test q isa BitVector
        @test length(q) == DataAPI.nrow(ht)
    end

    @testset "collect" begin
        # H5Table → Table
        g = SL.granule(GLAH06_fn)
        ht = SL.table(g)
        t = collect(ht)
        @test t isa SL.Table
        @test hasproperty(t, :height)
        @test hasproperty(t, :latitude)
        @test length(t.height) == DataAPI.nrow(ht)

        # PartitionedH5Table → PartitionedTable
        g8 = SL.granule(ATL08_fn)
        pt = SL.table(g8)
        ct = collect(pt)
        @test ct isa SL.PartitionedTable
        @test hasproperty(ct, :height)
        @test length(ct.height) == DataAPI.nrow(pt)
        @test length(ct) == length(pt.tables)
    end

    @testset "hasproperty on Table" begin
        g = SL.granule(GLAH06_fn)
        t = SL.points(g)
        @test hasproperty(t, :height)
        @test hasproperty(t, :latitude)
        @test !hasproperty(t, :nonexistent_column)
        @test :height in propertynames(t)
    end
end

@testset "Proj" begin
    pipe = SL.topex_to_wgs84_ellipsoid()
    pts = Proj.proj_trans.(pipe, Proj.PJ_FWD, [(0, 0, 0)])
    @test pts[1][3] ≈ -0.700000000
end

@testset "Tables on granule" begin
    g3 = SL.granule(ATL03_fn)
    @test Tables.istable(g3)
    @test Tables.columnaccess(g3)
    t = Tables.columntable(g3)
    @test length(t.longitude) == 4295809

    df = DataFrame(t)
    SL.materialize!(df)
    SL.in_bbox(df, (min_x = 0.0, min_y = 0.0, max_x = 1.0, max_y = 1.0))
    SL.in_bbox!(df, (min_x = 0.0, min_y = 0.0, max_x = 1.0, max_y = 1.0))
    @test length(df.longitude) == 0

    g14 = SL.granule(GLAH14_fn)
    @test Tables.istable(g14)
    t = Tables.columntable(g14)
    @test length(t.longitude) == 729117
end

@testset "DataFrame from table()" begin
    # Verify all granule types produce consistent DataFrames via table()
    # table() returns raw (unfiltered) data from all tracks
    g = SL.granule(ATL03_fn)
    df = DataFrame(SL.table(g))
    @test nrow(df) == 4295809
    @test ncol(df) >= 10
    @test all(length(col) == nrow(df) for col in eachcol(df))
    @test_throws ErrorException SL.table(g; tracks = ["not_a_track"])

    g = SL.granule(ATL06_fn)
    df = DataFrame(SL.table(g))
    @test nrow(df) == 213688
    @test all(length(col) == nrow(df) for col in eachcol(df))

    g = SL.granule(ATL08_fn)
    df = DataFrame(SL.table(g))
    @test nrow(df) == 4645
    @test all(length(col) == nrow(df) for col in eachcol(df))

    g = SL.granule(ATL12_fn)
    df = DataFrame(SL.table(g))
    @test nrow(df) == 1235
    @test all(length(col) == nrow(df) for col in eachcol(df))

    g = SL.granule(GEDI02_fn)
    df = DataFrame(SL.table(g))
    @test nrow(df) == 335462
    @test all(length(col) == nrow(df) for col in eachcol(df))

    g = SL.granule(GLAH06_fn)
    df = DataFrame(SL.table(g))
    @test nrow(df) == 5840
    @test all(length(col) == nrow(df) for col in eachcol(df))

    g = SL.granule(GLAH14_fn)
    df = DataFrame(SL.table(g))
    @test nrow(df) == 972280
    @test all(length(col) == nrow(df) for col in eachcol(df))
end

@testset "Table from points" begin
    # PartionedTable
    g = SL.granule(ATL08_fn)
    points = SL.points(g, step = 1)
    @test points isa SL.AbstractTable
    @test points isa SL.PartitionedTable

    t = SL.add_info(points)
    tt = SL.add_id(t)

    df = DataFrame(tt)
    first(df.id) == g.id
    first(df.version) == 6
    @test metadata(df) == metadata(points)
    metadata(df)["id"] == g.id
    metadata(df)["version"] == 6

    # Single table
    g = SL.granule(GLAH14_fn)
    points = SL.points(g, step = 1)
    @test points isa SL.AbstractTable
    @test points isa SL.Table

    t = SL.add_info(points)
    tt = SL.add_id(t)

    df = DataFrame(tt)
    first(df.id) == g.id
    first(df.version) == 32
    @test metadata(df) == metadata(points)
    metadata(df)["id"] == g.id
    metadata(df)["version"] == 32
end

@testset "GeoInterface" begin
    g = SL.granule(ATL08_fn)
    GeoInterface.testgeometry(g)
end

@testset "GeoInterface.crs per granule" begin
    # ICESat-2: ITRF2014 3D
    @test GeoInterface.crs(SL.granule(ATL03_fn)) == GeoFormatTypes.EPSG(7912)
    @test GeoInterface.crs(SL.granule(ATL06_fn)) == GeoFormatTypes.EPSG(7912)
    @test GeoInterface.crs(SL.granule(ATL08_fn)) == GeoFormatTypes.EPSG(7912)
    @test GeoInterface.crs(SL.granule(ATL12_fn)) == GeoFormatTypes.EPSG(7912)

    # GEDI: ITRF2014 3D
    @test GeoInterface.crs(SL.granule(GEDI02_fn)) == GeoFormatTypes.EPSG(7912)

    # ICESat: TOPEX/Poseidon (no EPSG; described as a ProjString).
    # PROJ accepts the string, which is the contract that matters for downstream code.
    crs_glah06 = GeoInterface.crs(SL.granule(GLAH06_fn))
    @test crs_glah06 isa GeoFormatTypes.ProjString
    @test occursin("a=6378136.3", crs_glah06.val)
    @test Proj.CRS(crs_glah06.val) isa Proj.CRS  # round-trips through PROJ
    @test GeoInterface.crs(SL.granule(GLAH14_fn)) == crs_glah06
end

struct UnknownGranule <: SpaceAltimetry.Granule end

@testset "GeoInterface granule accessors" begin
    g = SL.granule(GLAH06_fn)

    @test GeoInterface.geomtrait(g) isa GeoInterface.MultiPointTrait
    @test GeoInterface.ncoord(g) == 3

    n = GeoInterface.ngeom(g)
    @test n > 0

    # getgeom without index returns a lazy iterator of (lon, lat, height)
    geoms = GeoInterface.getgeom(g)
    first_pt = first(geoms)
    @test length(first_pt) == 3

    # getgeom with index returns a single tuple
    pt = GeoInterface.getgeom(g, 1)
    @test length(pt) == 3
    @test pt == first_pt

    # extent matches bounds()
    ext = GeoInterface.extent(g)
    @test ext isa Extent
    @test ext == convert(Extent, SL.bounds(g))

    # crs fallback for an unknown granule type
    @test GeoInterface.crs(UnknownGranule()) == GeoFormatTypes.EPSG(4326)
end

@testset "Line and Point geometries" begin
    l = SL.Line([0.0, 1.0, 2.0], [10.0, 11.0, 12.0], [100.0, 101.0, 102.0])
    p = SL.Point(1.0, 2.0, 3.0)

    @test GeoInterface.isgeometry(SL.Line)
    @test GeoInterface.geomtrait(l) isa GeoInterface.LineStringTrait
    @test GeoInterface.geomtrait(p) isa GeoInterface.PointTrait

    @test GeoInterface.ncoord(l) == 3
    @test GeoInterface.ngeom(l) == 3
    sub = GeoInterface.getgeom(l, 2)
    @test sub isa SL.Point
    @test GeoInterface.getcoord(sub, 1) == 1.0
    @test GeoInterface.getcoord(sub, 2) == 11.0
    @test GeoInterface.getcoord(sub, 3) == 101.0

    @test GeoInterface.ncoord(p) == 3
    @test GeoInterface.getcoord(p, 1) == 1.0
    @test GeoInterface.getcoord(p, 2) == 2.0
    @test GeoInterface.getcoord(p, 3) == 3.0
end

@testset "track_angle vector methods" begin
    # raw longitude/latitude vector method (geom.jl)
    angle = SL.track_angle([0.0, 0.0, 1.0], [0.0, 1.0, 1.0])
    @test length(angle) == 3
    @test angle[1] == angle[2]   # first angle is set to the second
    @test angle[3] ≈ 90.0
    @test_throws "`longitude` and `latitude` should have the same length." SL.track_angle([0.0, 1.0], [0.0])

    # granule + latitude-vector method (ICESat-2.jl)
    g = SL.granule(ATL08_fn)
    lats = Real[0.0, 30.0, 60.0]
    av = SL.track_angle(g, lats)
    @test length(av) == 3
    @test av[1] ≈ SL.track_angle(g, 0.0) atol = 1e-6
end

@testset "utils helpers" begin
    # granule() error paths
    @test_throws "Granule must be a .h5 file" SL.granule("foo.txt")
    @test_throws "Unknown granule." SL.granule("foo.h5")

    # netrc! writes to a temporary home folder here, never to the real ~/.netrc
    mktempdir() do home
        withenv("HOME" => home, "USERPROFILE" => home) do
            @test homedir() == home
            fn = SL.netrc!("user", "secret")
            @test dirname(fn) == home
            @test readlines(fn) == ["machine urs.earthdata.nasa.gov login user password secret"]
            Sys.iswindows() || @test filemode(fn) & 0o777 == 0o600

            # A second call replaces the Earthdata entry, also when it spans several
            # lines, and keeps the other entries and comments
            write(fn, """
                # my machines
                machine example.com login a password b
                machine urs.earthdata.nasa.gov
                    login user
                    password typo
                machine other.org login c password d

                """)
            Sys.iswindows() || chmod(fn, 0o644)
            SL.netrc!("user", "fixed")
            @test readlines(fn) == [
                "# my machines",
                "machine example.com login a password b",
                "machine other.org login c password d",
                "machine urs.earthdata.nasa.gov login user password fixed",
            ]
            Sys.iswindows() || @test filemode(fn) & 0o777 == 0o600
            SL.netrc!("user", "fixed")
            @test count(contains("urs.earthdata.nasa.gov"), readlines(fn)) == 1

            # A .netrc file cannot hold whitespace in a password
            @test_throws ArgumentError SL.netrc!("user", "with space")
        end
    end

    gs = SL.granules("data")

    # instantiate matches local files
    inst = SL.instantiate(gs, "data")
    @test length(inst) == length(gs)
    @test all(isfile, SL.url.(inst))

    # write_urls: in-place file, returns-path file, and IOStream variants
    tmp = SL.write_urls(gs)
    @test isfile(tmp)
    @test length(readlines(tmp)) == length(gs)
    rm(tmp)

    named = tempname()
    ret = SL.write_urls(named, gs)
    @test ret == abspath(named)
    @test length(readlines(named)) == length(gs)
    rm(named)

    # isvalid: real granule is valid, missing file is not
    @test SL.isvalid(gs[1])
    bogus = SL.granule(GLAH06_fn)
    bogus.url = "/nonexistent/path.h5"
    @test !SL.isvalid(bogus)

    # filter_rgt keeps only matching rgt/cycle
    g8 = SL.granule(ATL08_fn)
    i = SL.info(g8)
    @test length(SL.filter_rgt([g8], i.rgt, i.cycle)) == 1
    @test length(SL.filter_rgt([g8], i.rgt + 1, i.cycle)) == 0

    # Extent → NamedTuple conversion
    nt = convert(NamedTuple, Extent(X = (1.0, 3.0), Y = (2.0, 4.0)))
    @test nt == (min_x = 1.0, min_y = 2.0, max_x = 3.0, max_y = 4.0)
end

@testset "footprint" begin
    # CMR lists polygon points as `lat lon`, and `g.polygons` keeps that order;
    # `footprint` returns `[lon, lat]` (#118).
    mp = SL.parse_polygon([["27.0 8.9 27.1 9.1 53.6 4.6 27.0 8.9"]])
    @test mp == [[[[27.0, 8.9], [27.1, 9.1], [53.6, 4.6], [27.0, 8.9]]]]

    # A local ICESat-2 granule has no CMR polygons, but its file has a
    # bounding polygon in `orbit_info` (#120).
    g8 = SL.granule(ATL08_fn)
    @test isempty(g8.polygons)
    fp = footprint(g8)
    @test GeoInterface.trait(fp) isa GeoInterface.MultiPolygonTrait
    @test GeoInterface.crs(fp) == GeoFormatTypes.EPSG(4326)
    ring = only(only(GeoInterface.coordinates(fp)))
    lat = h5read(ATL08_fn, "orbit_info/bounding_polygon_lat1")
    lon = h5read(ATL08_fn, "orbit_info/bounding_polygon_lon1")
    @test ring == [[x, y] for (x, y) in zip(lon, lat)]
    @test first(ring) == last(ring)
    # [lon, lat] order: the data of this granule is at 175°E, 40°S
    @test all(p -> 170 < p[1] < 180 && -45 < p[2] < -30, ring)
    ext = GeoInterface.extent(fp)
    @test ext.X == extrema(lon) && ext.Y == extrema(lat)
    @test isempty(g8.polygons)  # reading the footprint doesn't change the granule

    @test length(only(only(GeoInterface.coordinates(footprint(SL.granule(ATL03_fn)))))) == 15
    @test length(only(only(GeoInterface.coordinates(footprint(SL.granule(ATL06_fn)))))) == 23

    # ATL12 stores its polygons in `orbit_info/bounding_polygons/`
    fp12 = GeoInterface.coordinates(footprint(SL.granule(ATL12_fn)))
    @test length.(only.(fp12)) == [11, 23, 51]
    @test all(r -> first(r) == last(r), only.(fp12))
    lon1 = h5read(ATL12_fn, "orbit_info/bounding_polygons/lon1")
    lat1 = h5read(ATL12_fn, "orbit_info/bounding_polygons/lat1")
    @test fp12[1][1] == [[x, y] for (x, y) in zip(lon1, lat1)]

    # GEDI and ICESat files have no footprint: the bounding box is returned as
    # a closed, counterclockwise ring, with a warning
    for fn in (GEDI02_fn, GLAH14_fn)
        g = SL.granule(fn)
        fp = @test_logs (:warn, r"has no footprint") footprint(g)
        @test GeoInterface.trait(fp) isa GeoInterface.MultiPolygonTrait
        ext = GeoInterface.extent(g)
        (xmin, xmax), (ymin, ymax) = ext.X, ext.Y
        @test GeoInterface.coordinates(fp) ==
              [[[[xmin, ymin], [xmax, ymin], [xmax, ymax], [xmin, ymax], [xmin, ymin]]]]
    end

    # Polygons from search are returned as `[lon, lat]`, without opening the file
    remote = SL.ICESat2_Granule{:ATL08}(g8.id, "https://example.com/$(g8.id)", g8.info, mp)
    fp = footprint(remote)
    @test GeoInterface.coordinates(fp) == [[[[8.9, 27.0], [9.1, 27.1], [4.6, 53.6], [8.9, 27.0]]]]
    @test GeoInterface.crs(fp) == GeoFormatTypes.EPSG(4326)
    @test remote.polygons == [[[[27.0, 8.9], [27.1, 9.1], [53.6, 4.6], [27.0, 8.9]]]]
    # A granule without polygons and without a local file has no footprint
    nopolys = SL.ICESat2_Granule{:ATL08}(g8.id, "https://example.com/$(g8.id)", g8.info, SL.MultiPolygonType())
    @test isnothing(footprint(nopolys))
    gedi = SL.granule(GEDI02_fn)
    @test isnothing(footprint(typeof(gedi)(gedi.id, "https://example.com/$(gedi.id)", gedi.info, SL.MultiPolygonType())))
end

@testset "exports used in the README" begin
    # `Extent` is re-exported, so the search quickstart needs no Extents package (#117)
    @test :Extent in names(SpaceAltimetry)
    @test SpaceAltimetry.Extent === Extents.Extent

    # Variable specs and transforms are exported (#121)
    for name in (
        :Variable,
        :Attribute,
        :ToDateTime,
        :ToDateTimeConst,
        :ToBool,
        :InvertBool,
        :SliceRow,
        :ExpandDims,
    )
        @test name in names(SpaceAltimetry)
        @test isconst(SpaceAltimetry, name)
    end

    # README "Select tracks or variables" example
    g = SL.granule(ATL08_fn)
    vars = SpaceAltimetry.default_variables(g)
    push!(vars, Variable(:slope, "land_segments/terrain/terrain_slope", Float32))
    t = table(g; variables = vars)
    @test :slope in Tables.columnnames(t)
    @test length(Tables.getcolumn(t, :slope)) == Tables.rowcount(t)
end

@testset "table attributes" begin
    # Attribute transforms are applied, and each track reads its own attributes
    for (fn, ids, strong) in (
        (ATL08_fn, Int8[1, 2, 3, 4, 5, 6], [true, false, true, false, true, false]),
        (ATL03_fn, Int8[1, 2, 3, 4, 5, 6], [true, false, true, false, true, false]),
        (GEDI02_fn, nothing, [false, false, false, false, true, true, true, true]),
    )
        t = SL.table(SL.granule(fn))
        isnothing(ids) || @test [Tables.getcolumn(p, :detector_id)[1] for p in t.tables] == ids
        @test [Tables.getcolumn(p, :strong_beam)[1] for p in t.tables] == strong
        @test Tables.getcolumn(t, :strong_beam) isa AbstractVector{Bool}
        isnothing(ids) || @test Tables.getcolumn(t, :detector_id) isa AbstractVector{Int8}
        close(t)
    end
end

@testset "ICESat-2 version 6 and 7" begin
    g3v6, g3v7 = SL.granule(ATL03v6_fn), SL.granule(ATL03_fn)
    g8v6, g8v7 = SL.granule(ATL08v6_fn), SL.granule(ATL08_fn)

    # Both versions give the same columns and column types
    coltypes(t) = (ct = Tables.columntable(t); [k => eltype(ct[k]) for k in keys(ct)])
    for (g6, g7) in ((g3v6, g3v7), (g8v6, g8v7))
        @test coltypes(SL.table(g6; tracks = ["gt1l"])) == coltypes(SL.table(g7; tracks = ["gt1l"]))
    end
    @test length(Tables.getcolumn(SL.table(g8v6; variables = SL.atl08_canopy_variables()), :height)) == 4981

    # The ATL08 flags are declared as UInt8 (version 7), but read in the type of
    # the file (version 6: Int32 and Int8), and convert to Bool the same way
    for (g, quality_type, phr_type) in ((g8v6, Int32, Int8), (g8v7, UInt8, UInt8))
        t = SL.table(g; tracks = ["gt1l"])
        terrain_flg, ph_removal_flag = h5open(g.url) do file
            read(file, "gt1l/land_segments/terrain_flg"), read(file, "gt1l/land_segments/ph_removal_flag")
        end
        @test eltype(terrain_flg) == quality_type
        @test eltype(ph_removal_flag) == phr_type
        @test Tables.getcolumn(t, :quality) == iszero.(terrain_flg)
        @test Tables.getcolumn(t, :phr) == .!iszero.(ph_removal_flag)
        @test eltype(Tables.getcolumn(t, :quality)) == Bool
        @test eltype(Tables.getcolumn(t, :phr)) == Bool
        close(t)
    end

    # ATL03 Quality keeps only nominal photons. Version 7 also labels photons in
    # saturated pulses, so it drops more photons than version 6.
    kept(g) = length(Tables.columntable(SL.table(g) |> ICESat2.Quality()).height)
    @test kept(g3v6) == 4251197  # of 4295820
    @test kept(g3v7) == 4149216  # of 4295809
end

@testset "points is deprecated" begin
    g = SL.granule(ATL12_fn)
    @test_deprecated r"use `table\(g\)`" SL.points(g)
    @test_deprecated r"use `table\(g\)`" DataFrame(g)
    g3 = SL.granule(ATL03_fn)
    @test_deprecated r"ICESat2.Classify" SL.classify(g3, SL.granule(ATL08_fn); tracks = ("gt1l",))
end

@testset "GEDI info helpers" begin
    gg = SL.granule(GEDI02_fn)
    @test SL.mission(gg) == :GEDI
    @test SL.info(gg).type == :GEDI02_A
    @test SL.sproduct(gg) == :GEDI02_A

    # v1 (non-V002) filename parsing is currently broken: the else-branch in
    # gedi_info does not assign `sub_orbit`/`pge_version`, which the returned
    # NamedTuple references, so it throws UndefVarError.
    @test_broken SL.gedi_info("GEDI02_A_2019110014613_O01991_T04905_02_001_01.h5").type == :GEDI02_A

    # version 3
    i3 = SL.gedi_info("GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003.h5")
    @test i3.version == 3
    @test i3.pge_version == 4
    @test i3.orbit == 9946
    @test i3.sub_orbit == 2
    g3 = SL.granule(GEDI02v3_fn)
    @test SL.gedi_version(gg) == 2
    @test SL.gedi_version(g3) == 3
    @test SL.gedi_version(GEDI_Granule{:GEDI02_A}("", "", (;), [])) == 3
    @test SL.gedi_version(GEDI_Granule{:GEDI02_A}("GEDI02_A_2019110014613_O01991_T04905_02_001_01.h5", "", (;), [])) == 1
    @test SL.gedi_algorithms(gg) == (1, 2, 3, 4, 5, 6)
    @test SL.gedi_algorithms(g3) == (1, 2, 5, 10)
    @test SL.gedi_quality_path(gg) == "quality_flag"
    @test SL.gedi_quality_path(g3) == "l2a_quality_flag_rel3"
    @test SL.gedi_quality_path(2) == "quality_flag"
    @test SL.gedi_quality_path(3) == "l2a_quality_flag_rel3"

    # The canopy variables take the product version, or a granule for its version
    quality_path(vars) = only(v.path for v in vars if v.name == :quality)
    @test quality_path(SL.gedi_l2a_canopy_variables(version = 2)) == "quality_flag"
    @test quality_path(SL.gedi_l2a_canopy_variables(version = 3)) == "l2a_quality_flag_rel3"
    @test quality_path(SL.gedi_l2a_canopy_variables(gg)) == "quality_flag"
    @test quality_path(SL.gedi_l2a_canopy_variables(g3)) == "l2a_quality_flag_rel3"
    # Without an argument they are deprecated, and read version 2 as before, so
    # code written for version 2 still runs on version 2 granules.
    vars = @test_deprecated r"pass the product version" SL.gedi_l2a_canopy_variables()
    @test quality_path(vars) == "quality_flag"
    t = Tables.columntable(SL.table(gg; variables = vars))
    @test eltype(t.quality) == Bool
    @test length(t.quality) == length(t.height) > 0

    # CMR producer ids: no extension up to version 2, `.h5` from version 3
    @test SL._fix_gedi_id("a.h5", 2) == "a"
    @test SL._fix_gedi_id("a", 3) == "a.h5"
    @test SL._fix_gedi_id(["a", "b.h5"], 3) == ["a.h5", "b.h5"]
    @test isnothing(SL._fix_gedi_id(nothing, 3))
end

@testset "ToLongitude180" begin
    # ICESat files store longitude from 0° to 360°, and table gives it as stored.
    # The GLAH14 test file crosses 180°.
    g = SL.granule(GLAH14_fn)
    raw = DataFrame(table(g))
    @test maximum(skipmissing(raw.longitude)) > 180
    @test minimum(skipmissing(raw.longitude)) >= 0

    # As an operation, ToLongitude180 shifts the values to -180° to 180°
    shifted = table(g) |> ToLongitude180() |> DataFrame
    lon = collect(skipmissing(shifted.longitude))
    @test all(x -> -180 <= x <= 180, lon)
    @test minimum(lon) < 0
    @test isequal(shifted.longitude, [ismissing(x) || x <= 180 ? x : x - 360 for x in raw.longitude])
    @test isequal(shifted.latitude, raw.latitude)

    # Then InExtent with negative longitudes finds the ICESat rows
    valid = [!ismissing(x) && !ismissing(y) for (x, y) in zip(shifted.longitude, shifted.latitude)]
    world = Extent(X = (-180.0, 180.0), Y = (-90.0, 90.0))
    @test nrow(table(g) |> ToLongitude180() |> InExtent(world) |> DataFrame) == count(valid)
    west = Extent(X = (-180.0, 0.0), Y = (-90.0, 90.0))
    nwest = count(valid .& [!ismissing(x) && x <= 0 for x in shifted.longitude])
    @test nrow(table(g) |> ToLongitude180() |> InExtent(west) |> DataFrame) == nwest > 0
    # Without it, longitudes above 180° fall outside the extent
    @test nrow(table(g) |> InExtent(west) |> DataFrame) == 0

    # As the transform of a Variable, it shifts the values when they are read
    vars = [
        Variable(:longitude, "Data_40HZ/Geolocation/d_lon", Float64, ToLongitude180()),
        Variable(:latitude, "Data_40HZ/Geolocation/d_lat", Float64),
    ]
    @test isequal(DataFrame(table(g; variables = vars)).longitude, shifted.longitude)

    # Longitudes from -180° to 180° stay as they are
    g8 = SL.granule(ATL08_fn)
    @test isequal(DataFrame(table(g8) |> ToLongitude180()).longitude, DataFrame(table(g8)).longitude)
end

@testset "explore works on files and granules" begin
    # Granules add methods to the generic H5Tables.explore
    @test SpaceAltimetry.explore === SpaceAltimetry.H5Tables.explore
    @test hasmethod(explore, Tuple{HDF5.File})
    @test hasmethod(explore, Tuple{AbstractString})
    @test hasmethod(explore, Tuple{SL.Granule})
    @test hasmethod(explore, Tuple{SL.ICESat_Granule})
end

@testset "table attributes keyword" begin
    # ICESat-2: each track group has its name in the attribute `groundtrack_id`
    g = SL.granule(ATL08_fn)
    attrs = push!(SL.default_attributes(g), Attribute(:track, "groundtrack_id"))
    t = table(g; attributes = attrs)
    @test [only(unique(DataFrame(p).track)) for p in Tables.partitions(t)] == collect(SL.default_tracks(g))
    @test :detector_id in propertynames(DataFrame(t))
    # Without it, there is no track column
    @test !(:track in propertynames(DataFrame(table(g))))

    # GEDI has no such attribute, but the dataset `beam` gives the beam of each shot
    gg = SL.granule(GEDI02_fn)
    vars = push!(SL.default_variables(gg), Variable(:beam, "beam", UInt16))
    tg = table(gg; variables = vars)
    for (track, p) in zip(SL.default_tracks(gg), Tables.partitions(tg))
        @test all(==(parse(Int, track[5:end]; base = 2)), DataFrame(p).beam)
    end

    # ICESat has no tracks: its attributes come from the root group
    g14 = SL.granule(GLAH14_fn)
    df14 = DataFrame(table(g14; attributes = [Attribute(:cycle, "Cycle")]))
    @test all(==("1"), df14.cycle)

    # A group is relative to the track, like a variable path; "/..." is absolute
    attrs = [
        Attribute(:track, "groundtrack_id"),
        Attribute(name = :level, group = "/", attribute = "level"),
        Attribute(name = :rate, group = "land_segments", attribute = "data_rate"),
    ]
    t = table(g; attributes = attrs)
    for (track, p) in zip(SL.default_tracks(g), Tables.partitions(t))
        dfp = DataFrame(p)
        @test all(==(track), dfp.track)
        @test all(==("L3A"), dfp.level)
        @test all(==(h5readattr(ATL08_fn, "$track/land_segments")["data_rate"]), dfp.rate)
    end

    # An absolute group is used as written for every track, also when table copies
    # the layout of the first track (as for ATL08)
    @test !SL._has_track_transform(SL.default_variables(g))
    t = table(g; attributes = [Attribute(name = :first, group = "/gt1l", attribute = "groundtrack_id")])
    @test all(p -> all(==("gt1l"), DataFrame(p).first), Tables.partitions(t))

    # ATL03 builds every track separately instead of copying the first one
    g3 = SL.granule(ATL03_fn)
    @test SL._has_track_transform(SL.default_variables(g3))
    t3 = table(g3; attributes = [Attribute(:track, "groundtrack_id")])
    @test [only(unique(Tables.getcolumn(p, :track))) for p in Tables.partitions(t3)] == collect(SL.default_tracks(g3))
end

@testset "H5Table attribute without a group" begin
    # An attribute without a group, or "/name", is read from the root group
    vars = [:lon => "Data_40HZ/Geolocation/d_lon"]
    t = SL.H5Tables.H5Table(GLAH14_fn; vars, attrs = [Attribute(:cycle, "Cycle")])
    @test all(==("1"), DataFrame(t).cycle)
    close(t)
    t = SL.H5Tables.H5Table(GLAH14_fn; vars, attrs = [:cycle2 => "/Cycle", :cycle3 => "Cycle"])
    df = DataFrame(t)
    @test all(==("1"), df.cycle2) && all(==("1"), df.cycle3)
    close(t)
end
