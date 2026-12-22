module SpaceAltimetryMakieExt

using Makie: Makie, @recipe, Point3d, scatter!
using SpaceAltimetry: SpaceAltimetry, Granule, ICESat_Granule, ICESat2_Granule, points, table
using Tables: Tables

@recipe GranulePlot (data,) begin
    "The name of the column that colors the points, or a color such as `:red`."
    color = :height
    "Plot each `step`-th row only."
    step = 1
    "The tracks to read, for a granule only."
    tracks = nothing
    "Exaggerate the heights by this factor. By default, the height of the box is 2/3 of its longest side."
    zscale = nothing
    markersize = 4
    Makie.filtered_attributes(Makie.Scatter, exclude = (:color, :markersize, :cycle))...
end

# `plot(t)` uses this recipe for granules and the tables of SpaceAltimetry.
const PlotTable = Union{
    Granule,
    SpaceAltimetry.H5Tables.H5Table,
    SpaceAltimetry.H5Tables.PartitionedH5Table,
    SpaceAltimetry.AbstractTable,
    SpaceAltimetry.OperationPipeline,
}
Makie.plottype(::PlotTable) = GranulePlot

# The table is read here, so the axis can use the data for its aspect.
Makie.used_attributes(::Type{<:GranulePlot}, data) = (:color, :step, :tracks)
Makie.convert_arguments(::Type{<:GranulePlot}, data; color = :height, step = 1, tracks = nothing) =
    (_plot_data(data; color, step, tracks),)

Makie.preferred_axis_type(::GranulePlot) = Makie.Axis3
function Makie.preferred_axis_attributes(::Type{Makie.Axis3}, p::GranulePlot)
    aspect = _aspect(p.data[], p.zscale[])
    xticks, yticks, zticks = _ticks.(aspect, maximum(aspect))
    return (; xlabel = "Longitude [°]", ylabel = "Latitude [°]", zlabel = "Height [m]", aspect, xticks, yticks, zticks)
end

# Fewer ticks on a short side of the box, so the labels do not overlap.
function _ticks(side, longest)
    n = clamp(round(Int, 5 * side / longest), 3, 5)
    return Makie.WilkinsonTicks(n; k_min = 2, k_max = n)
end

function Makie.plot!(p::GranulePlot)
    Makie.map!(d -> (Point3d.(d.lon, d.lat, d.z), d.color), p.attributes, [:data], [:points, :values])
    scatter!(p, p.attributes, p.points; color = p.values)
    return p
end

# The side lengths of the axis box: the horizontal sides in meters, with about
# 111 km for a degree of latitude, and cos(latitude) for a degree of longitude.
function _aspect(d, zscale)
    isempty(d.z) && return (1.0, 1.0, 2 / 3)
    meters = 111_320.0
    lat0 = (minimum(d.lat) + maximum(d.lat)) / 2
    x = (maximum(d.lon) - minimum(d.lon)) * meters * cosd(lat0)
    y = (maximum(d.lat) - minimum(d.lat)) * meters
    z = isnothing(zscale) ? 2 / 3 * max(x, y) : (maximum(d.z) - minimum(d.z)) * zscale
    longest = max(x, y, z)
    longest > 0 || return (1.0, 1.0, 2 / 3)
    return max.((x, y, z), longest / 100)  # keep a thin side visible
end

# `scatter(g)` worked before the recipe, so it still does, as in v0.5.1. It reads the
# data with the deprecated `points`, which corrects the ICESat heights and removes the
# GEDI shots of low quality, so the plot is the same as in v0.5.1.
Makie.used_attributes(::Type{<:Makie.Scatter}, ::Granule) = (:zscale, :tracks)
function Makie.convert_arguments(P::Type{<:Makie.Scatter}, g::Granule; zscale = 1, tracks = nothing)
    d = _plot_data(_points(g, tracks))
    return Makie.convert_arguments(P, d.lon .* 110_000 .* cosd.(d.lat), d.lat .* 110_000, d.z .* something(zscale, 1))
end

_points(g, ::Nothing) = points(g)
_points(::ICESat_Granule, tracks) = throw(ArgumentError("An ICESat granule has no tracks to select."))
_points(g::ICESat2_Granule{:ATL12}, tracks) = points(g, tracks)
_points(g, tracks) = points(g; tracks)

_number(::Missing) = NaN
_number(x::Real) = Float64(x)
_number(x) = throw(ArgumentError("Makie can only color by numbers, not by values of type $(typeof(x))."))

function _plot_data(g::Granule; tracks = nothing, kwargs...)
    g isa ICESat_Granule && !isnothing(tracks) &&
        throw(ArgumentError("An ICESat granule has no tracks to select."))
    t = isnothing(tracks) ? table(g) : table(g; tracks = collect(tracks))
    try
        return _plot_data(t; kwargs...)
    finally
        close(t)
    end
end

# Longitude, latitude, height and the `color` column of each `step`-th row of table `t`,
# as stored. If `color` is not a column name, it is a color for all points.
function _plot_data(t; color = :height, step = 1, tracks = nothing)
    isnothing(tracks) || throw(ArgumentError("`tracks` only works on a granule. For a table, use `table(g; tracks)`."))
    step isa Integer && step >= 1 || throw(ArgumentError("`step` must be a positive integer, not $step."))
    lon, lat, z, c = Float64[], Float64[], Float64[], Float64[]
    column = nothing
    for part in Tables.partitions(t)
        cols = Tables.columns(part)
        if isnothing(column)
            name = color isa Union{Symbol,AbstractString} ? Symbol(color) : nothing
            column = !isnothing(name) && name in Tables.columnnames(cols) ? name : false
        end
        longitude = Tables.getcolumn(cols, :longitude)
        rows = 1:step:length(longitude)
        height = _number.(view(Tables.getcolumn(cols, :height), rows))
        append!(lon, _number.(view(longitude, rows)))
        append!(lat, _number.(view(Tables.getcolumn(cols, :latitude), rows)))
        append!(z, height)
        # A column of an `H5Table` is read from the file each time, so the heights are read once.
        column === false || append!(c, column === :height ? height : _number.(view(Tables.getcolumn(cols, column), rows)))
    end
    keep = isfinite.(lon) .& isfinite.(lat) .& isfinite.(z)
    values = column === false ? color : c[keep]
    return (; lon = lon[keep], lat = lat[keep], z = z[keep], color = values, color_name = column === false ? nothing : column)
end

end
