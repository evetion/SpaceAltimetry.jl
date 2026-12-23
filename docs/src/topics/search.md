# Search & Discovery

SpaceAltimetry provides tools to find granules — both locally and from NASA's
Common Metadata Repository (CMR).

## Local Discovery

```julia
# Single file:
g = granule("ATL08_20201121151145_08920913_007_01.h5")

# All granules in a folder:
gs = granules("/data/icesat2/")
```

The file/folder functions detect the mission and product from the filename
automatically.

## Remote Search (NASA CMR)

```julia
using SpaceAltimetry, Dates

extent = Extent(X=(-10.0, 10.0), Y=(50.0, 60.0))

gs = search(:ICESat2, :ATL08; extent=extent, after=DateTime(2020, 1, 1))
```

This queries NASA's CMR API and returns a vector of granules with download URLs
and spatial footprints. The results are not guaranteed to contain data in your
extent, because CMR matches the extent with the coarse footprint of each granule.

### Search parameters

| Parameter | Type | Description |
|:----------|:-----|:------------|
| `extent` | `Extent` | Only granules whose (coarse) footprint intersects this box |
| `version` | `Int` | Data product version (default varies per mission) |
| `after` | `DateTime` | Only granules acquired after this date |
| `before` | `DateTime` | Only granules acquired before this date |
| `id` | `String` / `Vector{String}` | Specific granule ID(s) |

### Mission-specific defaults

Each mission has different default products and providers:

```julia
search(:ICESat2)          # defaults to ATL03, version 7
search(:ICESat2, :ATL08)  # ATL08, version 7
search(:GEDI)             # defaults to GEDI02_A, version 3
search(:ICESat)           # defaults to GLAH14, version 34
```

## Cross-product search

Find the matching granule of a different product for the same orbit/time:

```julia
# Find the ATL03 granule corresponding to an ATL08 granule
g08 = search(:ICESat2, :ATL08; extent=extent)[1]
g03 = search(g08, :ATL03)  # same orbit, different product
```

## Spatial footprints

Each granule from [`search`](@ref) carries a footprint polygon from the CMR metadata.
Get it with [`footprint(g)`](@ref footprint), as a `GeoInterface.MultiPolygon` of longitude and
latitude (EPSG:4326):

```julia
import GeoInterface as GI
g = gs[1]
fp = footprint(g)
GI.extent(fp)                    # bounding box of the footprint
lon, lat = GI.coordinates(fp)[1][1][1]   # first polygon, outer ring, first point
```

Packages that accept GeoInterface geometries, such as GeometryOps, accept the
footprint. `g.polygons` holds the same polygons as CMR lists them: nested
vectors of `[lat, lon]` points.

For a local granule from [`granule`](@ref) or [`granules`](@ref), `g.polygons` is empty, and
`footprint(g)` reads the footprint from the file. ICESat-2 files store it in
`orbit_info`. GEDI and ICESat files have no footprint, so `footprint(g)` returns
their bounding box (`GeoInterface.extent(g)`) as a polygon, and warns once.
A granule without polygons and without a local file returns `nothing`.

Makie can plot the footprint as a polygon. This plot shows the footprint of a local ATL08
granule with the data of the granule:

```@example footprint
using SpaceAltimetry, DataFrames, CairoMakie

g = granule("ATL08_20201121151145_08920913_007_01.h5")
df = DataFrame(table(g))

fig = Figure()
ax = Axis(fig[1, 1]; xlabel="Longitude [°]", ylabel="Latitude [°]")
poly!(ax, footprint(g); color=(:grey, 0.3), strokecolor=:black, strokewidth=1, label="Footprint")
scatter!(ax, df.longitude, df.latitude; markersize=3, label="Data")
axislegend(ax)
fig
```
