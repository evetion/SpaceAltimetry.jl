# Migration to v0.5

## Overview

The [`table()`](@ref table) function replaces [`points()`](@ref points) for reading data since v0.5. `points()` is
deprecated, and so is using a granule as a table (`DataFrame(g)`), which calls
`points()`. Use `DataFrame(table(g))` instead.

## Why `table()` replaces `points()`

`points(g)` read all its columns from the file at once, and it made choices
for you. For example, for GEDI it removed the shots of low quality, and for
ICESat it converted the heights to another ellipsoid. Your code did not show
these steps, and the columns were fixed.

`table(g)` reads a column only when you use it. It gives the values as the file
stores them, with `missing` where the file has no data. You choose the columns
with `variables` (see [Selecting variables](variables.md)). You apply filters
and transforms yourself, as [operations](operations.md), so each step is
visible in your code. For example, to get the good-quality GEDI shots:

```julia
# Old: points removed the low-quality shots for you
df = DataFrame(points(g))

# New: the quality filter is a step in your code
df = table(g) |> GEDI.Quality() |> DataFrame
```

## Quick migration table

| Old | New |
|:----|:----|
| `points(g)` | `table(g)` |
| `points(g; canopy=true)` | `table(g; variables=SpaceAltimetry.atl08_canopy_variables())` |
| `points(g; ground=true, canopy=true)` | Two calls + vcat |
| `points(g; tracks=["gt1l"])` | `table(g; tracks=["gt1l"])` |
| `classify(atl03, atl08)` | The operation `ICESat2.Classify(atl08)` on `table(atl03)` |

## What changed

### No automatic filtering (GEDI)

```julia
# Old: points() removed the low-quality shots
p = points(g)

# New: table() returns all shots; apply the same filter as an operation
df = table(g) |> GEDI.Quality() |> DataFrame
```

[`GEDI.Quality`](@ref) applies the same checks as `points(g)`. Filtering on the
`quality` and `surface` columns alone gives a different set of shots.

### No automatic reprojection (ICESat)

```julia
# Old: points() reprojected TOPEX → WGS84 automatically
p = points(g)

# New: raw TOPEX coordinates, reproject explicitly
t = table(g)
df = DataFrame(t)
dropmissing!(df, :height)
icesat_saturation_correct!(df)
topex_to_wgs84!(df)
```

With a `bbox`, `points()` also shifted the ICESat longitudes from 0° to 360°, as
the files store them, to −180° to 180°. `table()` gives them as stored. To shift them, use
[`ToLongitude180`](@ref), as in `table(g) |> ToLongitude180() |> DataFrame`.

### No classification column (ATL08/GEDI)

```julia
# Old: had :classification => "ground" or "high_canopy"
p = points(g; canopy=true)
p[1].classification  # "high_canopy"

# New: no classification column
t = table(g; variables=SpaceAltimetry.atl08_canopy_variables())
```

### ATL08 classes of ATL03 photons

`classify` is deprecated. Use the operation [`ICESat2.Classify`](@ref) as the
first operation in a pipe on `table(g)`:

```julia
# Old: points with a classification column
c = classify(atl03, atl08)

# New: an operation that adds the classification column
df = table(atl03) |> ICESat2.Classify(atl08) |> DataFrame
```

The classes have the names of the ATL08 file: `"noise"`, `"ground"`, `"canopy"`
and `"top_of_canopy"`. `classify` called the last two `"low_canopy"` and
`"high_canopy"`. A photon without a class is `missing`, which `classify` called
`"unclassified"`. A track without ATL08 classes keeps its photons, with
`missing` classes. `classify` left out these tracks.

### Track information

```julia
# Old:
p = points(g)
p[1].track  # "gt1l"

# New: use partitions — each partition corresponds to a track
t = table(g)
for part in Tables.partitions(t)
    # part is an H5Table for one track
    DataFrame(part)
end
```

### Filtering tracks

```julia
# Old:
p = points(g; tracks=["gt1l", "gt2l"])

# New:
t = table(g; tracks=["gt1l", "gt2l"])
```

## ICESat full pipeline

Replicating the old `points(g)` behavior for ICESat:

```julia
using SpaceAltimetry, DataFrames

g = granule("GLAH06_634_2131_002_0084_4_01_0001.H5")
t = table(g)
df = DataFrame(t)

# 1. Remove fill-value rows
dropmissing!(df, :height)

# 2. Apply saturation correction (old points did this automatically)
icesat_saturation_correct!(df)

# 3. Reproject TOPEX → WGS84 (old points did this automatically)
topex_to_wgs84!(df)

# 4. Compute quality flag and filter
q = icesat_quality(df)
df.quality = q
filter!(:quality => identity, df)
```

## GEDI full pipeline

Replicating the old `points(g)` behavior for GEDI:

```julia
g = granule("GEDI02_A_2019242104318_O04046_01_T02343_02_003_02_V002.h5")

# The same quality filter that points(g) applied
df = table(g) |> GEDI.Quality() |> DataFrame
```

## `points()` still works

`points()` is deprecated. It still works and returns the same data as before.
Julia shows the deprecation warning only when it runs with `--depwarn=yes`, as
`Pkg.test` does. A future release removes `points()`, so use `table()` in new
code.
