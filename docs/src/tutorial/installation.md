# Installation
Use the Julia built-in package manager:
```julia
] add SpaceAltimetry
```

Many examples also use [DataFrames.jl](https://github.com/JuliaData/DataFrames.jl)
to materialize tables. Julia only loads packages that are in your own
environment, so add it too, even though SpaceAltimetry depends on it:

```julia
] add DataFrames
```
