# ICESat-2
ICESat-2 is in a polar orbit to investigate ice sheets[^markus] using its Advanced Topographic Laser Altimeter System (ATLAS).

We currently support the ATL03, ATL06, ATL08 and ATL12 data products, at version 7 (the default for [`search`](@ref)). Files of earlier versions, such as version 6, can also be read, and [`table`](@ref)
gives the same columns for both. Some flags have new labels in version 7, such
as the ATL03 photon quality (see [ATL03](icesat2/ATL03.md#photon-quality)).

See their [website](https://icesat-2.gsfc.nasa.gov).

Use [`ICESat2.Quality`](@ref) with [`filter`](@ref) or in an operation pipeline to
retain the quality subset defined by ATL03, ATL06, or ATL08.

Use [`ICESat2.Classify`](@ref) in an operation pipeline to add the ATL08 class
(noise, ground, canopy or top of canopy) of each ATL03 photon.

[^markus]: Markus, Thorsten, Tom Neumann, Anthony Martino, Waleed Abdalati, Kelly Brunt, Beata Csatho, Sinead Farrell, et al. 2017. "The Ice, Cloud, and Land Elevation Satellite-2 (ICESat-2): Science Requirements, Concept, and Implementation." Remote Sensing of Environment 190 (March): 260–73. https://doi.org/10/gg3f7c.

## Coverage

- Data period: 14 October 2018 to now[^nsidc]
- Latitudes: 88° S to 88° N[^nsidc]
- Repeat: The same tracks every 91 days, with offsets to improve ground coverage

To see when ICESat-2 measured your area, search for the granules:

```julia
using SpaceAltimetry

area = Extent(X=(6.6, 7.1), Y=(45.7, 46.0))  # Mont Blanc massif
gs = search(:ICESat2, :ATL06; extent=area)
length(gs)                       # number of granules over the area
extrema(g -> info(g).date, gs)   # first and last date
```

`search` uses a coarse footprint of each granule, so some granules have no data
in a small area. See [Remote Search](search.md#remote-search-nasa-cmr).

[^nsidc]: NSIDC, [ATLAS/ICESat-2 L3A Land and Vegetation Height, Version 7](https://nsidc.org/data/atl08/versions/7).

## Products

- [ATL03](icesat2/ATL03.md) — Geolocated Photons
- [ATL06](icesat2/ATL06.md) — Land Ice Height
- [ATL08](icesat2/ATL08.md) — Vegetation Height
- [ATL12](icesat2/ATL12.md) — Ocean Surface Height
