using Printf: Printf, @sprintf

"""
    granule(filename::AbstractString)

Create a mission specific granule from a local .h5 filepath. For folder usage see
[`granules`](@ref).
"""
function granule(filename::AbstractString)
    _, ext = splitext(filename)
    lowercase(ext) != ".h5" && error("Granule must be a .h5 file")

    name = basename(filename)
    if startswith(name, "ATL")
        info = icesat2_info(name)
        return ICESat2_Granule{Symbol(info.type)}(name, filename, info, MultiPolygonType())
    elseif startswith(name, "GEDI")
        info = gedi_info(name)
        return GEDI_Granule{Symbol(info.type)}(name, filename, info, MultiPolygonType())
    elseif startswith(name, "GLAH")
        info = icesat_info(name)
        return ICESat_Granule{Symbol(info.type)}(name, filename, info, MultiPolygonType())
    else
        error("Unknown granule.")
    end
end

"""
    granules(foldername::AbstractString)

Create mission specific granules from a folder with .h5 files, using [`granule`](@ref).
"""
function granules(foldername::AbstractString)
    return [
        granule(joinpath(foldername, file)) for
        file in readdir(foldername) if lowercase(splitext(file)[end]) == ".h5" && !isfile("$(file).aria2")
    ]
end

"""
    instantiate(granules::Vector{<:Granule}, folder::AbstractString)

For a given list of `granules` from [`search`](@ref), match the granules to the local files
and return a new list of granules with the local filepaths if they exist.
"""
function instantiate(granules::Vector{T}, folder::AbstractString) where {T<:Granule}
    local_granules = Vector{eltype(granules)}()
    for granule in granules
        file = joinpath(folder, id(granule))
        if isfile(file)
            g = copy(granule)
            g.url = file
            push!(local_granules, g)
        end
    end
    @info "Found $(@sprintf("%.0f",(length(local_granules) / length(granules) * 100)))% of $(length(granules)) provided granules."
    local_granules
end


"""
    in_bbox(xyz::DataFrame, bbox::NamedTuple)
    in_bbox(g::Granule, bbox::NamedTuple)
    in_bbox(g::Vector{<:Granule}, bbox::NamedTuple)

Filter to what falls inside the bounding box `bbox`, given as a
`NamedTuple` with fields `(min_x, min_y, max_x, max_y)`.

For a `DataFrame` of points, return the subset of rows whose `:longitude`
and `:latitude` fall within `bbox`. For a single [`Granule`](@ref), return
`true` if the granule's [`bounds`](@ref) overlap `bbox`. For a vector of
granules, return the granules whose bounds overlap `bbox`.

!!! warning

    The granule methods open each `.h5` file to read its bounds, so they
    are slow. See [`bounds`](@ref).
"""
function in_bbox(xyz::DataFrame, bbox::NamedTuple{(:min_x, :min_y, :max_x, :max_y),NTuple{4,Float64}})
    subset(
        xyz,
        :longitude => x -> (bbox.min_x .<= x .<= bbox.max_x),
        :latitude => y -> (bbox.min_y .<= y .<= bbox.max_y),
    )
end
function in_bbox!(xyz::DataFrame, bbox::NamedTuple{(:min_x, :min_y, :max_x, :max_y),NTuple{4,Float64}})
    subset!(
        xyz,
        :longitude => x -> (bbox.min_x .<= x .<= bbox.max_x),
        :latitude => y -> (bbox.min_y .<= y .<= bbox.max_y),
    )
end

function intersect(
    a::NamedTuple{(:min_x, :min_y, :max_x, :max_y),NTuple{4,Float64}},
    b::NamedTuple{(:min_x, :min_y, :max_x, :max_y),NTuple{4,Float64}},
)
    !(b.min_x > a.max_x || b.max_x < a.min_x || b.min_y > a.max_y || b.max_y < a.min_y)
end

function in_bbox(g::G, bbox::NamedTuple{(:min_x, :min_y, :max_x, :max_y),NTuple{4,Float64}}) where {G<:Granule}
    box = bounds(g)
    intersect((; box.min_x, box.min_y, box.max_x, box.max_y), bbox)
end

function in_bbox(g::Vector{G}, bbox::NamedTuple{(:min_x, :min_y, :max_x, :max_y),NTuple{4,Float64}}) where {G<:Granule}
    m = in_bbox.(g, Ref(bbox))
    g[m]
end

url(g::Granule) = g.url
urls(g::Vector{<:Granule}) = getfield.(g, :url)

"""
    write_urls(fn::String, granules::Vector{<:Granule})

Write all granule urls to a file.
"""
function write_urls(fn::String, granules::AbstractVector{<:Granule})
    open(fn, "w") do f
        write_urls(f, granules)
    end
    abspath(fn)
end

function write_urls(granules::AbstractVector{<:Granule})
    fn, io = mktemp()
    write_urls(io, granules)
    close(io)
    fn
end

function write_urls(f::IOStream, granules::AbstractVector{<:Granule})
    for granule in granules
        println(f, url(granule))
    end
end

"""
    isvalid(g::Granule)

Checks if a granule is has a valid, local and non-corrupt .h5 file. Can be combined with
[`rm(::Granule)`](@ref) to remove invalid granules.
"""
function isvalid(granule::Granule)
    try
        HDF5.h5open(url(granule), "r") do file
            keys(file)
        end
        return true
    catch e
        @error "Granule at $(granule.url) failed with $e."
        return false
    end
end

"""
    netrc!(username, password)

Save your NASA Earthdata Login username and password in the `.netrc` file in your
home folder. Downloads with `Downloads`, `aria2c`, `curl` and `wget` read your
username and password from this file. On Windows, an existing `_netrc` is used
when there is no `.netrc`, as libcurl does.

If the file already has an entry for `urs.earthdata.nasa.gov`, `netrc!` replaces it,
so you can run it again to correct your username or password. Other entries and
comments stay. A username or password with whitespace raises an `ArgumentError`,
because a `.netrc` file cannot hold it.

The file holds your password as plain text, so `netrc!` makes it readable and
writable only by you (permissions `600`). Returns the path of the file. This calls
`EarthData.netrc!` of EarthData.jl.
"""
netrc!(username, password) = EarthData.netrc!(username, password)

function filter_rgt(granules::Vector{<:Granule}, rgt::Int, cycle::Int)
    results = Vector{Granule}()
    for granule in granules
        i = info(granule)
        if i.rgt == rgt && i.cycle == cycle
            push!(results, granule)
        end
    end
    results
end

function Base.convert(::Type{Extent}, nt::NamedTuple{(:min_x, :min_y, :max_x, :max_y)})
    Extent(X = (nt.min_x, nt.max_x), Y = (nt.min_y, nt.max_y))
end

function Base.convert(
    ::Type{NamedTuple},
    nt::Extent{(:X, :Y)},
)
    (; min_x = nt.X[1], min_y = nt.Y[1], max_x = nt.X[2], max_y = nt.Y[2])
end
