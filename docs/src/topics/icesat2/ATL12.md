# ATL12 — Ocean Surface Height

Version 7 — [User Guide](https://nsidc.org/sites/default/files/documents/user-guide/atl12-v007-userguide.pdf) · [ATBD](https://nsidc.org/sites/default/files/documents/technical-reference/icesat2_atl12_atbd_v007.pdf)

```@setup atl12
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

ATL12 provides along-track sea surface heights.

## Quick Start

```julia
using SpaceAltimetry, DataFrames

g = granule("ATL12_20220404110409_01891501_007_02.h5")
t = table(g)
df = DataFrame(t)
```

## Default Columns

```@example atl12
g = dummy(ICESat2_Granule{:ATL12}) # hide
vars_table(SpaceAltimetry.default_variables(g); attrs=SpaceAltimetry.default_attributes(g)) # hide
```
