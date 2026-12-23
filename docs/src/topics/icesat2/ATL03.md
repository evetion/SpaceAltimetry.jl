# ATL03 — Geolocated Photons

Version 7 — [User Guide](https://nsidc.org/sites/default/files/documents/user-guide/atl03-v007-userguide.pdf) · [ATBD](https://nsidc.org/sites/default/files/documents/technical-reference/icesat2_atl03_atbd_v007.pdf)

```@setup atl03
using SpaceAltimetry
using SpaceAltimetry.H5Tables: ToDateTime, ToDateTimeConst, ToBool, InvertBool, SliceRow
using Markdown

function resolved_type(v)
    f = v.f
    if f isa ToDateTime || f isa ToDateTimeConst
        "DateTime"
    elseif f isa ToBool || f isa InvertBool
        "Bool"
    else
        string(v.eltype)
    end
end

function vars_table(vars; attrs=nothing)
    header = "| Column | HDF5 Path | Type |\n|:---|:---|:---|\n"
    rows = ["`$(v.name)` | `$(v.path)` | $(resolved_type(v))" for v in vars]
    if attrs !== nothing
        for a in attrs
            rows = push!(rows, "`$(a.name)` | attribute | $(a.eltype == Any ? "—" : string(a.eltype))")
        end
    end
    Markdown.parse(header * join(["| " * r * " |" for r in rows], "\n"))
end

dummy(T) = T("", "", (;), [])
```

ATL03 provides geolocated photon data — every individual photon detected by
the ATLAS instrument. This is the highest-resolution ICESat-2 product.

## Quick Start

```julia
using SpaceAltimetry, DataFrames

g = granule("ATL03_20201121151145_08920913_007_01.h5")
t = table(g)
df = DataFrame(t)
```

## Default Columns

```@example atl03
g = dummy(ICESat2_Granule{:ATL03}) # hide
vars_table(SpaceAltimetry.default_variables(g); attrs=SpaceAltimetry.default_attributes(g)) # hide
```

## Default Tracks

```@example atl03
g = dummy(ICESat2_Granule{:ATL03}) # hide
SpaceAltimetry.default_tracks(g)
```

## Filtering by Confidence

```julia
df = DataFrame(t)
# Keep only high-confidence photons
filter!(:confidence => >=(3), df)
```

## Photon Quality

The `:quality` column holds the `quality_ph` label of each photon, and
[`ICESat2.Quality`](@ref) keeps the `nominal` photons. Version 7 added labels
for photons in nearly (`tx_part_sat`) or fully (`tx_full_sat`) saturated
pulses. Version 6 has no saturation flag, so there these photons are `nominal`.
So on version 7, [`ICESat2.Quality`](@ref) also drops the photons in saturated pulses.
To keep them:

```julia
df = DataFrame(table(g))
filter!(:quality => in(("nominal", "tx_part_sat", "tx_full_sat")), df)
```
