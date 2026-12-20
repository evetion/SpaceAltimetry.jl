# ICESat-2
ICESat-2 is in a polar orbit to investigate ice sheets[^markus] using its Advanced Topographic Laser Altimeter System (ATLAS).

We currently support the ATL03, ATL06, ATL08 and ATL12 data products, at version 7 (the default for `search`). Files of earlier versions, such as version 6, can also be read, and `table`
gives the same columns for both. Some flags have new labels in version 7, such
as the ATL03 photon quality (see [ATL03](icesat2/ATL03.md#photon-quality)).

See their [website](https://icesat-2.gsfc.nasa.gov).

Use [`ICESat2.Quality`](@ref) with `filter` or in an operation pipeline to
retain the quality subset defined by ATL03, ATL06, or ATL08.

[^markus]: Markus, Thorsten, Tom Neumann, Anthony Martino, Waleed Abdalati, Kelly Brunt, Beata Csatho, Sinead Farrell, et al. 2017. "The Ice, Cloud, and Land Elevation Satellite-2 (ICESat-2): Science Requirements, Concept, and Implementation." Remote Sensing of Environment 190 (March): 260–73. https://doi.org/10/gg3f7c.

## Products

- [ATL03](icesat2/ATL03.md) — Geolocated Photons
- [ATL06](icesat2/ATL06.md) — Land Ice Height
- [ATL08](icesat2/ATL08.md) — Vegetation Height
- [ATL12](icesat2/ATL12.md) — Ocean Surface Height
