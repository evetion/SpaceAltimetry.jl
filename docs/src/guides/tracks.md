# Track Filtering

A granule is one file. It holds the measurements along one part of the orbit
of the satellite. ICESat-2 and GEDI measure with several laser beams at the
same time. Each beam makes its own line of measurements on the ground, called
a track. The tracks of one granule are side by side and have the same
measurement times. Other granules hold other places and other times.

By default, [`table(g)`](@ref table) reads all tracks, with one partition per track. A
`DataFrame` of it holds the rows of all tracks. The `datetime`, `longitude` and
`latitude` columns give the time and the place of each row. Use the `tracks`
keyword to read only some tracks.

## ICESat-2 beams

ICESat-2 has ground tracks for 6 beams in 3 pairs: `gt1l` and `gt1r`, `gt2l` and `gt2r`, `gt3l`
and `gt3r` (`gt1l` stands for ground track 1, left). The pairs are about 3.3 km apart, and the two beams of a pair are
about 90 m apart. In each pair, one beam is strong and one is weak. Which one
is strong depends on the orientation of the spacecraft. The `strong_beam`
column tells you.

```julia
using SpaceAltimetry

g = granule("ATL08_20201121151145_08920913_007_01.h5")

# Only left beams
t = table(g; tracks=["gt1l", "gt2l", "gt3l"])

# Single beam
t = table(g; tracks=["gt1l"])
```

## GEDI beams

GEDI has ground tracks for 8 beams: `BEAM0000`, `BEAM0001`, `BEAM0010`, `BEAM0011`,
`BEAM0101`, `BEAM0110`, `BEAM1000`, `BEAM1011`. Their tracks are about 600 m
apart. The last four are full power beams, the first four are coverage beams.
The `strong_beam` column is `true` for the full power beams.

```julia
g = granule("GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003.h5")

# Full-power beams only
t = table(g; tracks=["BEAM0101", "BEAM0110", "BEAM1000", "BEAM1011"])
```

## Default tracks

To see what tracks are read by default for a granule, use
[`default_tracks`](@ref SpaceAltimetry.default_tracks):

```julia
SpaceAltimetry.default_tracks(g)
# ("gt1l", "gt1r", "gt2l", "gt2r", "gt3l", "gt3r")  for ICESat-2
# ("BEAM0000", ..., "BEAM1011")                       for GEDI
```

ICESat (GLAH) has only one beam, so `table(g)` returns a single table without
tracks.

## Add a track column

The table has no column with the name of the track. For ICESat-2, each track
group has its name in the attribute `groundtrack_id`. Add this attribute to the
default attributes:

```@example tracks
using SpaceAltimetry, DataFrames, CairoMakie

g = granule("ATL08_20201121151145_08920913_007_01.h5")
attributes = push!(SpaceAltimetry.default_attributes(g), Attribute(:track, "groundtrack_id"))
t = table(g; attributes)
```

This map shows the tracks of the granule in a small area. The two beams of a
pair are close together, and the pairs are about 3.3 km apart:

```@example tracks
df = DataFrame(t)
area = filter(row -> !ismissing(row.latitude) && -40.6 < row.latitude < -40.4, df)

fig = Figure()
ax = Axis(fig[1, 1]; xlabel="Longitude [°]", ylabel="Latitude [°]")
for (key, rows) in pairs(groupby(area, :track))
    scatter!(ax, rows.longitude, rows.latitude; markersize=6, label=key.track)
end
Legend(fig[1, 2], ax, "Track")
fig
```

GEDI has no such attribute. Its dataset `beam` gives the number of the beam
for each shot, such as 6 for `BEAM0110`:

```julia
variables = push!(SpaceAltimetry.default_variables(g), Variable(:beam, "beam", UInt16))
t = table(g; variables)
```

## Iterating over tracks

Each partition in a [`PartitionedH5Table`](@ref SpaceAltimetry.H5Tables.PartitionedH5Table) corresponds to one track:

```julia
using DataFrames, Tables

t = table(g)
for part in Tables.partitions(t)
    df = DataFrame(part)
    # process one track at a time
end
```
