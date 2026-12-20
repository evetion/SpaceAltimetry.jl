# Data

## Reading

```@autodocs
Private = false
Modules = [SpaceAltimetry]
Pages   = ["table.jl"]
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
