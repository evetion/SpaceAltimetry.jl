# Operations

An operation changes a table. There are three kinds:

- A filter removes rows, for example the rows of low quality.
- A transform changes the values in columns, for example it converts heights to another reference surface.
- A join adds columns from another granule, for example the ATL08 class of each ATL03 photon. It keeps all rows.

## Available operations

| Operation | Kind | Products | What it does |
|:----------|:-----|:---------|:-------------|
| [`InExtent(ext)`](@ref InExtent) | filter | all | Keeps the rows with a `longitude` and `latitude` inside the extent `ext` |
| [`ToLongitude180()`](@ref ToLongitude180) | transform | all | Shifts `longitude` from 0°–360° to −180°–180°. ICESat stores longitude from 0° to 360° |
| [`ToEGM2008()`](@ref ToEGM2008) | transform | all | Converts `height` from the WGS84 ellipsoid to the EGM2008 geoid. For ICESat, apply `ICESat.TopexToWGS84()` first |
| [`ICESat.Quality()`](@ref ICESat.Quality) | filter | GLAH06, GLAH14 | Keeps the high-quality returns |
| [`ICESat.SaturationCorrect()`](@ref ICESat.SaturationCorrect) | transform | GLAH06, GLAH14 | Adds the saturation correction to `height` |
| [`ICESat.TopexToWGS84()`](@ref ICESat.TopexToWGS84) | transform | GLAH06, GLAH14 | Converts `height` from the TOPEX/Poseidon ellipsoid to the WGS84 ellipsoid |
| [`ICESat2.Quality()`](@ref ICESat2.Quality) | filter | ATL03, ATL06, ATL08 | Keeps the rows that the product marks as good quality |
| [`ICESat2.Classify(atl08)`](@ref ICESat2.Classify) | join | ATL03 | Adds the `classification` column, with the class that the ATL08 granule `atl08` gives each photon |
| [`GEDI.Quality()`](@ref GEDI.Quality) | filter | L2A | Keeps the shots that pass the L2A quality checks |
| [`GEDI.Sensitivity(gt)`](@ref GEDI.Sensitivity) | filter | L2A | Keeps the shots with a `sensitivity` above `gt` (0.9 by default) and at most 1 |

The docstring of each operation and the product pages give the exact criteria.

## Use one operation

Give the table to the operation with the pipe `|>`, then give the result to
`DataFrame`. This example keeps the good-quality rows of an ATL08 granule and
plots the heights along the track:

```@example operations
using SpaceAltimetry, DataFrames, CairoMakie

g = granule("ATL08_20201121151145_08920913_007_01.h5")

all_rows = table(g) |> DataFrame
good = table(g) |> ICESat2.Quality() |> DataFrame
nrow(all_rows), nrow(good)
```

The plot shows all rows in grey and the rows that `ICESat2.Quality()` keeps in blue:

```@example operations
fig = Figure()
ax = Axis(fig[1, 1]; xlabel="Latitude [°]", ylabel="Height [m +WGS84 ellipsoid]")
scatter!(ax, all_rows.latitude, all_rows.height; color=:grey, markersize=4, label="All rows")
scatter!(ax, good.latitude, good.height; markersize=4, label="ICESat2.Quality()")
axislegend(ax)
fig
```

## Chain operations

To apply more operations, put them one after the other in the pipe. Make the
`DataFrame` at the end:

```julia
g = granule("GLAH14_634_1102_001_0071_0_01_0001.H5")
ext = Extent(X=(0.0, 180.0), Y=(-80.0, -60.0))

df = table(g) |>
    ICESat.SaturationCorrect() |>
    InExtent(ext) |>
    ICESat.Quality() |>
    DataFrame
```

[`table(g)`](@ref table) does not read the data at once. Each operation in the pipe tells
which columns it needs, also columns that are not in the table, such as
quality flags. At the end of the pipe, SpaceAltimetry reads all these columns
from the file one time. Then it applies the operations from left to right. To
get the tables of SpaceAltimetry instead of a `DataFrame`, end the pipe with
`collect`.

The column metadata of the pipe, which `colmetadata` and `DataFrame` give, is
the metadata in the file, changed by the operations. A transform adds a
sentence to the `description` of each column that it changes, such as "SpaceAltimetry
converted this height to the EGM2008 geoid with ToEGM2008()." A join adds the
metadata of its columns.

## Join another granule

A join adds columns from another granule. This example adds the ATL08 class of
each photon to an ATL03 table, and then keeps the photons of good quality. The
photons that ATL08 did not classify get `missing`:

```julia
atl03 = granule("ATL03_20201121151145_08920913_007_01.h5")
atl08 = granule("ATL08_20201121151145_08920913_007_01.h5")

df = table(atl03; tracks=["gt3l"]) |>
    ICESat2.Classify(atl08) |>
    ICESat2.Quality() |>
    DataFrame
```

A join reads the other granule for each track of the table, and it needs all
rows of the track. Put it first in a pipe on `table(g)`, before filters and
transforms. After `DataFrame` or `collect`, the table does not have the tracks.

## filter and map

You can also apply one operation with [`filter`](@ref) for a filter, or [`map`](@ref) for a
transform:

```julia
t = table(g)
t1 = map(ICESat.SaturationCorrect(), t)  # reads the data now
t2 = filter(ICESat.Quality(), t1)
```

`filter` and `map` read the data at once. A later operation cannot then read
the columns that are not in the table. Use them for one operation, or when the
table already has all the columns that the later operations need.
