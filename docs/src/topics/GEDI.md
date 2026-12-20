# GEDI
GEDI—launched in 2018—is attached to the ISS and investigates global ecosystems[^dub].

We currently only support the L2A product, at version 2 and version 3 (released 2026).
[`search`](@ref) returns version 3 by default; pass `version = 2` for version 2.

See their [website](https://gedi.umd.edu).

Use [`GEDI.Quality`](@ref) with [`filter`](@ref) or in an operation pipeline to apply
the full algorithm-aware L2A quality criteria used by
[`points`](@ref)`(g; filtered=true)`. Apply [`GEDI.Sensitivity`](@ref)
afterwards to retain returns above a sensitivity threshold.

[^dub]: Dubayah, Ralph, James Bryan Blair, Scott Goetz, Lola Fatoyinbo, Matthew Hansen, Sean Healey, Michelle Hofton, et al. 2020. "The Global Ecosystem Dynamics Investigation: High-Resolution Laser Ranging of the Earth's Forests and Topography." Science of Remote Sensing 1 (June): 100002. https://doi.org/10/ggjxx8.

## Coverage

| | |
|:--|:--|
| Data period | April 2019 to now. GEDI was stored on the ISS from 17 March 2023[^status], and CMR has no granules between 16 March 2023 and 26 April 2024 |
| Latitudes | 51.6° S to 51.6° N[^hancock] |

To see when GEDI measured your area, search for the granules:

```julia
using SpaceAltimetry

area = Extent(X=(6.6, 7.1), Y=(45.7, 46.0))  # Mont Blanc massif
gs = search(:GEDI, :GEDI02_A; extent=area)
length(gs)                       # number of granules over the area
extrema(g -> info(g).date, gs)   # first and last date
```

`search` uses a coarse footprint of each granule, so some granules have no data
in a small area. See [Remote Search](search.md#remote-search-nasa-cmr).

[^status]: GEDI, [Current Mission Status](https://gedi.umd.edu/mission-status/).
[^hancock]: Hancock, Steven, John Armston, Michelle Hofton, Xiaoli Sun, Hao Tang, Laura I. Duncanson, James R. Kellner, and Ralph Dubayah. 2019. "The GEDI Simulator: A Large-Footprint Waveform Lidar Simulator for Calibration and Validation of Spaceborne Missions." Earth and Space Science 6 (2): 294–310. https://doi.org/10.1029/2018EA000506.

## Products

- [L2A](gedi/L2A.md) — Ground Elevation & Canopy Height
