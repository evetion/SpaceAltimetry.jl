# API reference

## Operations

```@docs
Operation
Filter
Transform
Join
SpaceAltimetry.OperationPipeline
filter(::Filter, ::SpaceAltimetry.OpTable)
filter!(::Filter, ::SpaceAltimetry.OpTable)
map(::Transform, ::SpaceAltimetry.OpTable)
map!(::Transform, ::SpaceAltimetry.OpTable)
InExtent
ToLongitude180
ICESat.Quality
ICESat.SaturationCorrect
ICESat.TopexToWGS84
ICESat2.Quality
ICESat2.Classify
GEDI.Quality
GEDI.Sensitivity
```

## Plotting

If Makie and a backend, such as CairoMakie or GLMakie, are loaded, `plot(t)`
gives a 3D plot of the points of `t`. `t` is a granule, the result of
[`table`](@ref), or the result of an [`Operation`](@ref). `plot!(ax, t)` adds
the points to the axis `ax`. `plot` does not work on other tables, such as a
`DataFrame`.

The axes show the longitude, latitude and height as they are stored. For
example, ICESat stores longitudes from 0° to 360°. Use [`ToLongitude180`](@ref)
to shift them. The box of the axes has the true horizontal proportions of the
points of `t`, with about 111 km for each degree. Rows without a position or a
height are not plotted.

Keywords:
- `color`: the name of a column with numbers, which colors the points, or a color such as `:red`.
  Points with a missing value get the `nan_color`, which is transparent by default.
- `step`: plot each `step`-th row only, which is faster for large tables.
- `tracks`: the tracks to read, for a granule only. See [`table`](@ref). An ICESat granule has no tracks.
- `zscale`: exaggerate the heights by this factor. The height of the box is then the
  range of the heights, multiplied by `zscale`. By default, the height of the box is
  2/3 of its longest side. The ticks always show the stored heights.

The other keywords of Makie's `scatter`, such as `markersize`, `colormap` and
`colorrange`, also work.

`scatter(g)` gives the plot of version 0.5.1, with distances in meters. It reads
the data with the deprecated [`points`](@ref), which changes some data. For
example, `points` corrects the ICESat heights and removes the GEDI shots of low
quality. `plot(g)` shows all shots of a GEDI granule. To plot the shots of
good quality, use `plot(table(g) |> GEDI.Quality())`.

```julia
using CairoMakie
plot(g; tracks = ["gt1l"], color = :quality)
plot(table(g) |> ICESat2.Quality(); zscale = 50)
```

## ICESat helpers

```@docs
topex_to_wgs84!
icesat_saturation_correct!
icesat_quality
```

```@index
```
