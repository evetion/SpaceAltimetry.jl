# API reference

## Operations

```@docs
Operation
Filter
Transform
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
GEDI.Quality
GEDI.Sensitivity
```

## ICESat helpers

```@docs
topex_to_wgs84!
icesat_saturation_correct!
icesat_quality
```

```@index
```
