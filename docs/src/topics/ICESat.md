# ICESat
The Ice, Cloud, and land Elevation Satellite (1) (ICESat) was the first earth-based LiDAR satellite[^schutz], launched in 2003, with the primary goal of ice sheet monitoring. It had an elevation accuracy of several cm[^schutz] and measured from 2003 to 2009.

We currently support the GLAH06 (Global Elevation) and GLAH14 (Land Surface) data products (at version 34).

See their [website](https://icesat.gsfc.nasa.gov/icesat/).

Mission-specific filters and transforms are available under the exported
`ICESat` module, including [`ICESat.Quality`](@ref),
[`ICESat.SaturationCorrect`](@ref), and [`ICESat.TopexToWGS84`](@ref).

[^schutz]: Schutz, B. E., H. J. Zwally, C. A. Shuman, D. Hancock, and J. P. DiMarzio. 2005. "Overview of the ICESat Mission." Geophysical Research Letters 32 (21). https://doi.org/10/bzbspg.

## Coverage

| | |
|:--|:--|
| Data period | 20 February 2003 to 11 October 2009, in measurement campaigns of about one month[^nsidc] |
| Latitudes | 86° S to 86° N[^nsidc] |

To see how many granules cover your area, search for them:

```julia
using SpaceAltimetry

area = Extent(X=(6.6, 7.1), Y=(45.7, 46.0))  # Mont Blanc massif
gs = search(:ICESat, :GLAH06; extent=area)
length(gs)                       # number of granules over the area
```

ICESat file names have no date, so [`info(g)`](@ref info) has no date for ICESat granules.
[`search`](@ref) uses a coarse footprint of each granule, so some granules have no data
in a small area. See [Remote Search](search.md#remote-search-nasa-cmr).

[^nsidc]: NSIDC, [GLAS/ICESat L1B Global Elevation Data (HDF5), Version 34](https://nsidc.org/data/glah06/versions/34).

## Products

- [GLAH06](icesat/GLAH06.md) — Global Elevation
- [GLAH14](icesat/GLAH14.md) — Land Surface Elevation
