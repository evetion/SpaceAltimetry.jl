# Data

## Reading

```@autodocs
Private = false
Modules = [SpaceAltimetry]
Pages   = ["table.jl"]
```

```@docs
SpaceAltimetry.default_variables
SpaceAltimetry.default_tracks
SpaceAltimetry.default_attributes
```

## Generic HDF5 tables

The `SpaceAltimetry.H5Tables` module reads any HDF5 file as a table.

```@docs
SpaceAltimetry.H5Tables.H5Table
SpaceAltimetry.H5Tables.PartitionedH5Table
SpaceAltimetry.H5Tables.explore(::SpaceAltimetry.H5Tables.HDF5.File)
SpaceAltimetry.H5Tables.select
```

### Source interface

A source gives an `H5Table` its HDF5 file. An `HDF5.File` is the simplest
source. A granule is a richer source: it knows its default variables.

```@docs
SpaceAltimetry.H5Tables.h5handle
SpaceAltimetry.H5Tables.source_metadata
SpaceAltimetry.H5Tables.resolve_variable
```

## Variables and transforms

```@docs
Variable
Attribute
ToDateTime
ToDateTimeConst
ToBool
InvertBool
SliceRow
ExpandDims
```

## ICESat
```@autodocs
Private = false
Modules = [SpaceAltimetry]
Pages   = ["GLAH06.jl", "GLAH14.jl"]
```

## ICESat-2
```@autodocs
Private = false
Modules = [SpaceAltimetry]
Pages   = ["ATL03.jl", "ATL06.jl", "ATL08.jl", "ATL12.jl"]
```

```@docs
SpaceAltimetry.atl08_canopy_variables
```

## GEDI
```@autodocs
Private = false
Modules = [SpaceAltimetry]
Pages   = ["L2A.jl"]
```

```@docs
SpaceAltimetry.gedi_l2a_canopy_variables
SpaceAltimetry.gedi_version
SpaceAltimetry.gedi_algorithms
SpaceAltimetry.gedi_quality_path
```
