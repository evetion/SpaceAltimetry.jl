const MakieExt = Base.get_extension(SpaceAltimetry, :SpaceAltimetryMakieExt)

@testset "Makie extension" begin
    # The box has the true horizontal proportions; zscale sets its height
    d = (lon = [0.0, 1.0], lat = [0.0, 1.0], z = [0.0, 100.0])
    x, y, z = MakieExt._aspect(d, nothing)
    @test x ≈ 111_320 * cosd(0.5)
    @test y ≈ 111_320
    @test z ≈ 2 / 3 * 111_320
    @test MakieExt._aspect(d, 500)[3] ≈ 50_000
    @test MakieExt._aspect(d, 1)[3] ≈ 111_320 / 100  # a thin side stays visible
    @test MakieExt._aspect((lon = [1.0], lat = [1.0], z = [1.0]), nothing) == (1.0, 1.0, 2 / 3)
    @test MakieExt._aspect((lon = Float64[], lat = Float64[], z = Float64[]), nothing) == (1.0, 1.0, 2 / 3)
    @test MakieExt._ticks(0.1, 1.0).k_ideal == 3
    @test MakieExt._ticks(1.0, 1.0).k_ideal == 5

    granule = SL.granule(ATL06_fn)
    data = MakieExt._plot_data(granule; tracks = ("gt1l",), step = 100, color = :h_li_sigma)
    @test data.color_name == :h_li_sigma
    @test length(data.lon) == length(data.lat) == length(data.z) == length(data.color)
    @test !isempty(data.lon)

    # `step` keeps each step-th row, and rows without a position or height are left out
    rows = DataFrame(table(granule; tracks = ["gt1l"]))[1:100:end, :]
    rows = dropmissing(rows, [:longitude, :latitude, :height])
    @test data.lon == Float64.(rows.longitude)
    @test data.lat == Float64.(rows.latitude)
    @test data.z == Float64.(rows.height)
    @test isequal(data.color, Float64.(coalesce.(rows.h_li_sigma, NaN)))

    # The same points from a granule, its table and any other table
    @test MakieExt._plot_data(granule).z ==
          MakieExt._plot_data(table(granule)).z ==
          MakieExt._plot_data(DataFrame(table(granule))).z

    # The default color is the height
    heights = MakieExt._plot_data(granule; step = 10)
    @test heights.color_name === :height
    @test heights.color == heights.z

    # A color that is not a column name is a color for all points
    @test MakieExt._plot_data(granule; color = :red).color === :red
    @test MakieExt._plot_data(granule; color = "height").color_name === :height

    @test_throws ArgumentError MakieExt._plot_data(table(granule); tracks = ("gt1l",))
    @test_throws ArgumentError MakieExt._plot_data(granule; color = :datetime)
    @test_throws ArgumentError MakieExt._plot_data(granule; step = 0)

    # ICESat longitudes are plotted as stored, from 0° to 360°, and ICESat has no tracks
    icesat = SL.granule(GLAH14_fn)
    lon = MakieExt._plot_data(icesat; step = 100).lon
    @test minimum(lon) >= 0 && maximum(lon) > 180
    @test_throws ArgumentError MakieExt._plot_data(icesat; tracks = ["gt1l"])

    photons = SL.granule(ATL03_fn)
    @test !isempty(MakieExt._plot_data(photons; tracks = ("gt1l",), step = 1000, color = :confidence).z)

    @test Makie.plottype(granule) === MakieExt.GranulePlot
    @test Makie.plottype(table(granule)) === MakieExt.GranulePlot
    @test Makie.plottype(table(granule) |> ICESat2.Quality()) === MakieExt.GranulePlot
    figure, axis, pl = Makie.plot(granule; tracks = ("gt1l",), step = 100)
    @test figure isa Makie.Figure
    @test axis isa Makie.Axis3
    @test axis.xlabel[] == "Longitude [°]"
    @test pl isa MakieExt.GranulePlot
    @test [p[1] for p in pl.points[]] == data.lon
    @test axis.aspect[] == MakieExt._aspect(data, nothing)

    # zscale changes the box, not the points
    _, scaled_axis, scaled = Makie.plot(granule; tracks = ("gt1l",), step = 100, zscale = 5)
    @test scaled.points[] == pl.points[]
    @test scaled_axis.aspect[] == MakieExt._aspect(data, 5)

    # scatter(g) gives the plot of v0.5.1, in meters, with the data of `points`
    _, _, sc = Makie.scatter(granule; tracks = ("gt1l",), zscale = 5)
    @test sc isa Makie.Scatter
    all_rows = MakieExt._plot_data(SL.points(granule; tracks = ("gt1l",)))
    @test length(sc.positions[]) == length(all_rows.z)
    @test first(sc.positions[])[1] ≈ all_rows.lon[1] * 110_000 * cosd(all_rows.lat[1])
    @test first(sc.positions[])[3] ≈ all_rows.z[1] * 5

    # `points` removes the GEDI shots of low quality, and `table` keeps them
    gedi = SL.granule(GEDI02_fn)
    _, _, legacy = Makie.scatter(gedi; tracks = ("BEAM0101",))
    good = MakieExt._plot_data(SL.points(gedi; tracks = ("BEAM0101",)))
    @test length(legacy.positions[]) == length(good.z)
    @test length(good.z) < length(MakieExt._plot_data(gedi; tracks = ("BEAM0101",)).z)
    @test last.(legacy.positions[]) ≈ good.z
    # ATL12 `points` takes the tracks as a positional argument
    _, _, ocean = Makie.scatter(SL.granule(ATL12_fn); tracks = ("gt1l",))
    @test !isempty(ocean.positions[])
    @test length(ocean.positions[]) == length(MakieExt._plot_data(SL.granule(ATL12_fn); tracks = ("gt1l",)).z)
    @test_throws ArgumentError MakieExt._points(icesat, ["gt1l"])
    _, _, red = Makie.plot(granule; color = :red, colorrange = (0, 1), nan_color = :grey, marker = :rect)
    @test red isa MakieExt.GranulePlot

    # plot works on the result of an operation, and plot! adds to an existing axis
    _, _, all_rows = Makie.plot(table(granule))
    _, _, filtered = Makie.plot(table(granule) |> ICESat2.Quality())
    @test length(filtered.points[]) < length(all_rows.points[])
    ax = Makie.Axis3(Makie.Figure()[1, 1])
    @test Makie.plot!(ax, granule; tracks = ("gt1l",)) isa MakieExt.GranulePlot
end
