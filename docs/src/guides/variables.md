# Selecting Variables

By default, [`table(g)`](@ref table) reads a curated set of variables for each product.
You can customize which columns you get.

## Viewing defaults

[`default_variables`](@ref SpaceAltimetry.default_variables) gives the columns
that `table(g)` reads:

```julia
using SpaceAltimetry

g = granule("ATL08_20201121151145_08920913_007_01.h5")
vars = SpaceAltimetry.default_variables(g)
```

Each [`Variable`](@ref) has a name, HDF5 path, element type, and optional transform.

## Adding extra columns

Append to the defaults:

```julia
vars = SpaceAltimetry.default_variables(g)
push!(vars, Variable(:slope, "land_segments/terrain/terrain_slope", Float32))
push!(vars, Variable(:canopy_h, "land_segments/canopy/h_mean_canopy", Float32))

t = table(g; variables=vars)
```

## Canopy height variants

ATL08 and GEDI have different variables for their ground and canopy measurements. By default, the
`height` column of `table(g)` is the height of the ground. The canopy variants
put the height of the vegetation in the `height` column instead. For ATL08, use
[`atl08_canopy_variables`](@ref SpaceAltimetry.atl08_canopy_variables). For
GEDI, use [`gedi_l2a_canopy_variables`](@ref SpaceAltimetry.gedi_l2a_canopy_variables).

| Product | Default `height` (ground) | Canopy `height` (vegetation) |
|:--------|:--------------------------|:-----------------------------|
| ATL08 | `h_te_mean`, the mean height of the ground in each 100 m segment | `h_mean_canopy_abs`, the mean height of the vegetation in each segment |
| GEDI L2A | `elev_lowestmode`, the lowest return of each shot, which is usually the ground | `elev_highestreturn`, the highest return of each shot, which is usually the top of the vegetation |

Both heights are above the ellipsoid.

```julia
# ATL08 canopy (reads h_mean_canopy_abs instead of h_te_mean)
t = table(g; variables=SpaceAltimetry.atl08_canopy_variables())

# GEDI canopy (reads elev_highestreturn instead of elev_lowestmode),
# for a version 3 GEDI granule g
t = table(g; variables=SpaceAltimetry.gedi_l2a_canopy_variables(version = 3))
```

For GEDI, pass the product version, here `version = 3`, so the quality flag matches the
granule. [`gedi_l2a_canopy_variables(g)`](@ref SpaceAltimetry.gedi_l2a_canopy_variables) takes the version from the granule `g`.

The height of the vegetation above the ground is in the ATL08 dataset
`h_mean_canopy`. Add it as a column, as in [Adding extra columns](#adding-extra-columns).
This plot shows it along one track of an ATL08 granule:

```@example canopy
using SpaceAltimetry, DataFrames, CairoMakie

g = granule("ATL08_20201121151145_08920913_007_01.h5")
canopy_height = Variable(:canopy_height, "land_segments/canopy/h_mean_canopy", Float32)
variables = push!(SpaceAltimetry.default_variables(g), canopy_height)
df = DataFrame(table(g; tracks=["gt1l"], variables))

fig = Figure()
ax = Axis(fig[1, 1]; xlabel="Latitude [°]", ylabel="Vegetation height above the ground [m]")
scatter!(ax, df.latitude, df.canopy_height; markersize=4)
fig
```

## Custom variable from scratch

A `Variable` needs at minimum a name, path, and type:

```julia
Variable(:my_col, "land_segments/some/dataset", Float32)
```

With a transform (applied at read time):

```julia
Variable(:is_land, "land_segments/surf_type", Int8, ToBool())
Variable(:time, "land_segments/delta_time", Float64,
    ToDateTime("/ancillary_data/atlas_sdp_gps_epoch", SpaceAltimetry.gps_offset))
```

Direct [`H5Table`](@ref SpaceAltimetry.H5Tables.H5Table) construction uses the same `Variable` form for transformed
columns:

```julia
SpaceAltimetry.H5Tables.H5Table(file; vars=[
    Variable(:is_land, "land_segments/surf_type", Int8, ToBool()),
])
```

Available transforms:

| Transform | Effect |
|:----------|:-------|
| [`ToBool()`](@ref ToBool) | nonzero → `true` |
| [`InvertBool()`](@ref InvertBool) | zero → `true` |
| [`ToDateTime(epoch_path, offset)`](@ref ToDateTime) | delta_time → DateTime |
| [`ToDateTimeConst(offset)`](@ref ToDateTimeConst) | delta_time → DateTime (fixed epoch) |
| [`SliceRow(n)`](@ref SliceRow) | take row `n` from 2D dataset |
| [`ToLongitude180()`](@ref ToLongitude180) | longitude 0°–360° → −180°–180° |

## Attributes

Attributes ([`Attribute`](@ref)) are scalar metadata attached to each track
(partition). [`default_attributes`](@ref SpaceAltimetry.default_attributes) gives
them:

```julia
attrs = SpaceAltimetry.default_attributes(g)
```

They become constant columns in the resulting table (e.g., `:detector_id`,
`:strong_beam`).

To read other attributes, give your own list to `table` with the `attributes`
keyword. See [Add a track column](tracks.md#add-a-track-column) for an example.

## Explore interactively

If you do not know what a file holds, use [`explore`](@ref):

```julia
t = explore(g)
```

`explore` shows the groups and datasets of the file as a tree in the terminal.
Use the keyboard to select datasets:

1. Press ↑ and ↓ to move. Press → to open a group and ← to close it.
2. Press Space on a dataset to select it. A selected dataset turns green. A grey `[-]` marks a dataset that does not fit in one table with your selection.
3. Press Enter to finish.

`explore` then returns a table with the selected datasets, which you can give to
`DataFrame`. For a granule, it reads the selected datasets from every track. If
you press Enter before you select a dataset, `explore` stops with an error.
Press Ctrl-C to stop without a table. The docstring of
[`explore`](@ref SpaceAltimetry.H5Tables.explore(::SpaceAltimetry.H5Tables.HDF5.File)) lists more keys.
