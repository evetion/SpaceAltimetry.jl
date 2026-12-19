# Selecting Variables

By default, `table(g)` reads a curated set of variables for each product.
You can customize which columns you get.

## Viewing defaults

```julia
using SpaceAltimetry

g = granule("ATL08_20201121151145_08920913_007_01.h5")
vars = SpaceAltimetry.default_variables(g)
```

Each `Variable` has a name, HDF5 path, element type, and optional transform.

## Adding extra columns

Append to the defaults:

```julia
vars = SpaceAltimetry.default_variables(g)
push!(vars, Variable(:slope, "land_segments/terrain/terrain_slope", Float32))
push!(vars, Variable(:canopy_h, "land_segments/canopy/h_mean_canopy", Float32))

t = table(g; variables=vars)
```

## Canopy height variants

ATL08 and GEDI have pre-defined canopy variable sets:

```julia
# ATL08 canopy (reads h_mean_canopy_abs instead of h_te_mean)
t = table(g; variables=SpaceAltimetry.atl08_canopy_variables())

# GEDI canopy (reads elev_highestreturn instead of elev_lowestmode),
# for a version 3 GEDI granule g
t = table(g; variables=SpaceAltimetry.gedi_l2a_canopy_variables(version = 3))
```

For GEDI, pass the product version, here `version = 3`, so the quality flag matches the
granule. `gedi_l2a_canopy_variables(g)` takes the version from the granule `g`.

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

Direct `H5Table` construction uses the same `Variable` form for transformed
columns:

```julia
SpaceAltimetry.H5Tables.H5Table(file; vars=[
    Variable(:is_land, "land_segments/surf_type", Int8, ToBool()),
])
```

Available transforms:

| Transform | Effect |
|:----------|:-------|
| `ToBool()` | nonzero → `true` |
| `InvertBool()` | zero → `true` |
| `ToDateTime(epoch_path, offset)` | delta_time → DateTime |
| `ToDateTimeConst(offset)` | delta_time → DateTime (fixed epoch) |
| `SliceRow(n)` | take row `n` from 2D dataset |

## Attributes

Attributes are scalar metadata attached to each track (partition):

```julia
attrs = SpaceAltimetry.default_attributes(g)
```

They become constant columns in the resulting table (e.g., `:detector_id`,
`:strong_beam`).

## Explore interactively

Don't know what's in the file? Use `explore`:

```julia
t = explore(g)
```

This opens an interactive browser showing all datasets, their dimensions,
and lets you select variables visually. The result is an `H5Table` ready
for `DataFrame(t)`.
