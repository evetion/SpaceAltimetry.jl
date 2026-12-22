#!/usr/bin/env julia
#=
Fetch only the parts of an ATL08 or GEDI L2A granule that the archive needs, with HTTP
range requests, instead of downloading the whole file.

    julia --project=. range_read.jl get <product> <granule id> [<out.h5>]
    julia --project=. range_read.jl bench <product> [--n=4] [--granules=16] [--requests=128]
                                          [--connections=8] [--seed=1] [--order=range,full] [--dir=...]

The result is a sparse file with the size of the original, in which only the needed bytes
are filled in, so `build_atl08` and `build_gedi` read it like the full file. ONLY the
variables of the archive scripts can be read from it: other data reads as zeros.

- ATL08 v007 is written with paged aggregation: the metadata is at the front of the file,
  so that is fetched first, and HDF5 itself then lists the chunks of the variables.
- GEDI v003 has its metadata scattered over the file. The groups, object headers and chunk
  indexes are parsed here, with the beams and variables in parallel.

`bench` fetches the same granules with range reads and with aria2c (as `tile.jl` does),
and checks that both give the same table and metadata.
=#

include("tile.jl")

import Downloads
import Random
using SpaceAltimetry: HDF5

const Curl = Downloads.Curl
const BLOCK = 32 * 1024        # metadata is fetched in blocks of this size
const GAP = 256 * 1024         # ranges closer than this are fetched as one
const PIECE = 8 * 1024^2       # and larger ranges are split into pieces of this size
const FRONT = 3 * 1024^2       # the metadata at the front of an ATL08 file (2.1-2.2 MB seen)
const UNDEFINED = typemax(UInt64)

# ─── HTTP ─────────────────────────────────────────────────────────────────────

"""
The connections to one data center. `login` follows the Earthdata redirects with ~/.netrc
and keeps the session in a cookie jar, so only the first granule has to log in. `pool` is
used for the signed urls. `slots` limits the simultaneous requests over all granules.
"""
struct Client
    login::Downloads.Downloader
    first_login::ReentrantLock
    logged_in::Ref{Bool}
    pool::Vector{Downloads.Downloader}
    slots::Base.Semaphore
    nrequests::Ref{Int}
    nbytes::Ref{Int}
    nretries::Ref{Int}
end

function Client(; requests = 128, connections = 8)
    jar = tempname()
    close(open(jar, "w"))
    chmod(jar, 0o600)
    atexit(() -> rm(jar; force = true))
    login = Downloads.Downloader()
    login.easy_hook = (easy, _) -> begin
        Curl.setopt(easy, Curl.CURLOPT_NETRC, Curl.CURL_NETRC_OPTIONAL)
        Curl.setopt(easy, Curl.CURLOPT_COOKIEFILE, jar)
        Curl.setopt(easy, Curl.CURLOPT_COOKIEJAR, jar)
    end
    pool = [Downloads.Downloader() for _ in 1:connections]
    return Client(login, ReentrantLock(), Ref(false), pool, Base.Semaphore(requests), Ref(0), Ref(0), Ref(0))
end

"""Bytes `from:to` (zero-based, inclusive) of `url`, with the response. A request that stalls
is stopped after 30 s; tried 5 times."""
function get_range(c::Client, downloader, url, from, to)
    # The signed urls hold a signature and the user name: never show the query.
    shown = first(split(url, '?'))
    problem = ""
    for attempt in 1:5
        attempt > 1 && (c.nretries[] += 1; sleep(0.5 * 2.0^(attempt - 2) * (1 + rand())))
        out = IOBuffer(; sizehint = to - from + 1)
        r = Base.acquire(c.slots) do
            c.nrequests[] += 1
            Downloads.request(url; output = out, headers = ["Range" => "bytes=$from-$to"], downloader, throw = false, timeout = 30)
        end
        if r isa Downloads.RequestError
            problem = "curl error $(r.code)"
        elseif r.status == 206
            data = take!(out)
            m = match(r"bytes (\d+)-(\d+)/(\d+)", something(header(r, "content-range"), ""))
            isnothing(m) && error("No Content-Range for $shown")
            a, b, total = parse.(Int, m.captures)
            if a == from && b == min(to, total - 1) && length(data) == b - a + 1
                c.nbytes[] += length(data)
                return data, r, total
            end
            problem = "got bytes $a-$b ($(length(data)) bytes) instead of $from-$to"
        else
            problem = "HTTP status $(r.status)"
            r.status in (401, 404) && break
        end
    end
    error("Can't read bytes $from-$to of $shown: $problem")
end

function header(r, name)
    i = findfirst(h -> lowercase(first(h)) == name, r.headers)
    return isnothing(i) ? nothing : last(r.headers[i])
end

# ─── Sparse file ──────────────────────────────────────────────────────────────

struct RangeFile
    client::Client
    url::String                # signed, valid for about an hour
    io::IOStream
    size::Int
    blocks::Dict{Int,Task}     # metadata blocks that are fetched, or being fetched
    links::Dict{UInt64,Task}   # contents of the groups, by the address of their header
end

"""Open the granule at `url`, with its first `n` bytes, writing to the sparse file `path`."""
function RangeFile(c::Client, url, path; n)
    n = cld(n, BLOCK) * BLOCK
    open_url() = get_range(c, c.login, url, 0, n - 1)
    # Only the first granule logs in (about 10 s). The others wait for that, and then use its
    # session, at the same time.
    first_open = c.logged_in[] ? nothing : lock(c.first_login) do
        c.logged_in[] && return nothing
        x = open_url()
        c.logged_in[] = true
        x
    end
    data, r, total = isnothing(first_open) ? open_url() : first_open
    io = open(path, "w+")
    truncate(io, total)
    f = RangeFile(c, r.url, io, total, Dict{Int,Task}(), Dict{UInt64,Task}())
    store(f, 0, data)
    done = @async nothing
    foreach(i -> f.blocks[i] = done, 0:fld(length(data), BLOCK)-1)
    return f
end

# All tasks of a file are started with `@async`, thus run on one thread: a seek with a
# write or read is never interrupted by those of another task.
store(f::RangeFile, offset, data) = (seek(f.io, offset); write(f.io, data); nothing)

function fetch_range(f::RangeFile, from, to)
    c = f.client
    data, _, _ = get_range(c, c.pool[mod1(c.nrequests[] + 1, length(c.pool))], f.url, from, to)
    return store(f, from, data)
end

"""`n` bytes of metadata at `offset`; the blocks that aren't there yet are fetched."""
function bytes(f::RangeFile, offset::Integer, n::Integer)
    offset = Int(offset)
    offset + n <= f.size || error("Metadata at $offset lies outside the file")
    bs = fld(offset, BLOCK):fld(offset + n - 1, BLOCK)
    new = filter(b -> !haskey(f.blocks, b), bs)
    if !isempty(new)
        # From the first to the last new block in one request.
        a, b = first(new), last(new)
        t = @async fetch_range(f, a * BLOCK, min((b + 1) * BLOCK, f.size) - 1)
        foreach(i -> f.blocks[i] = t, new)
    end
    foreach(b -> wait(f.blocks[b]), bs)
    seek(f.io, offset)
    return read(f.io, n)
end

"""Merge `(offset, size)` ranges that are less than `gap` apart, and split them into pieces."""
function merge_ranges(ranges; gap = GAP, piece = PIECE)
    out = Tuple{Int,Int}[]
    for (o, n) in sort(ranges)
        if !isempty(out) && o - sum(last(out)) <= gap
            a, m = out[end]
            out[end] = (a, max(m, o + n - a))
        else
            push!(out, (o, n))
        end
    end
    return [(a, min(piece, o + n - a)) for (o, n) in out for a in o:piece:o+n-1]
end

function fetch_data(f::RangeFile, ranges)
    @sync for (o, n) in merge_ranges(ranges)
        @async fetch_range(f, o, o + n - 1)
    end
    return
end

# ─── HDF5 metadata of superblock version 0 (GEDI) ─────────────────────────────

u16(b, i) = Int(ltoh(reinterpret(UInt16, b[i+1:i+2])[1]))   # `i` is a zero-based offset
u32(b, i) = Int(ltoh(reinterpret(UInt32, b[i+1:i+4])[1]))
u64(b, i) = ltoh(reinterpret(UInt64, b[i+1:i+8])[1])
signature(b, s) = b[1:4] == codeunits(s) || error("Expected HDF5 signature $s")

"""Messages `(type, data)` of the version 1 object header at `addr`."""
function messages(f::RangeFile, addr)
    h = bytes(f, addr, 16)
    h[1] == 1 || error("Unsupported HDF5 object header version $(h[1])")
    out = Tuple{Int,Vector{UInt8}}[]
    parts = [(Int(addr) + 16, u32(h, 8))]
    while !isempty(parts)
        b = bytes(f, popfirst!(parts)...)
        i = 0
        while i + 8 <= length(b)
            type, n = u16(b, i), u16(b, i + 2)
            data = b[i+9:i+8+n]
            type == 0x10 ? push!(parts, (Int(u64(data, 0)), Int(u64(data, 8)))) : push!(out, (type, data))
            i += 8 + n
        end
    end
    heaps = unique!(reduce(vcat, (heap_addresses(d) for (t, d) in out if t == 0x0c); init = UInt64[]))
    asyncmap(a -> fetch_heap(f, a), heaps)
    return out
end

"""Global heaps with the text of the attribute message `b`, if it is of variable length."""
function heap_addresses(b)
    b[1] in 1:3 || error("Unsupported HDF5 attribute version $(b[1])")
    pad(n) = b[1] == 1 ? cld(n, 8) * 8 : n
    type = (b[1] == 3 ? 9 : 8) + pad(u16(b, 2))
    b[type+1] & 0x0f == 9 || return UInt64[]    # datatype class 9: variable length
    data = type + pad(u16(b, 4)) + pad(u16(b, 6))
    # Each element is a length (4 bytes), a heap address (8) and an index (4).
    addrs = [u64(b, o + 4) for o in data:16:length(b)-16 if u32(b, o) > 0]
    return filter!(a -> a != 0 && a != UNDEFINED, addrs)
end

function fetch_heap(f::RangeFile, addr)
    b = bytes(f, addr, 16)
    signature(b, "GCOL")
    bytes(f, addr, u64(b, 8))
    return
end

message(ms, type) = (i = findfirst(m -> m[1] == type, ms); isnothing(i) ? nothing : ms[i][2])

"""Names and object header addresses in the group with its header at `addr`."""
function read_links(f::RangeFile, addr)
    table = message(messages(f, addr), 0x11)
    isnothing(table) && error("HDF5 group without a symbol table")
    leaf_k, node_k = (sb = bytes(f, 0, 24); (u16(sb, 16), u16(sb, 18)))
    heap = bytes(f, u64(table, 8), 32)
    signature(heap, "HEAP")
    names = bytes(f, u64(heap, 24), u64(heap, 8))
    out = Dict{String,UInt64}()
    function node(a)
        b = bytes(f, a, 24 + 2node_k * 16 + 8)
        signature(b, "TREE")
        asyncmap(0:u16(b, 6)-1) do i
            child = u64(b, 32 + 16i)
            b[6] > 0 && return node(child)
            s = bytes(f, child, 8 + 2leaf_k * 40)
            signature(s, "SNOD")
            for j in 0:u16(s, 6)-1
                o = Int(u64(s, 8 + 40j))
                stop = findnext(iszero, names, o + 1)
                out[String(names[o+1:stop-1])] = u64(s, 16 + 40j)
            end
        end
        return
    end
    node(u64(table, 0))
    return out
end

links(f::RangeFile, addr) = fetch(get!(() -> (@async read_links(f, addr)), f.links, addr))

"""Address of the object header of `path`."""
function object(f::RangeFile, path)
    sb = bytes(f, 0, 96)
    sb[9] == 0 || error("Unsupported HDF5 superblock version $(sb[9])")
    addr = u64(sb, 64)
    for name in split(path, '/'; keepempty = false)
        l = links(f, addr)
        haskey(l, name) || error("$path doesn't exist")
        addr = l[name]
    end
    return addr
end

"""Offsets and sizes of the data of the dataset at `path`."""
function data_ranges(f::RangeFile, path)
    layout = message(messages(f, object(f, path)), 0x08)
    isnothing(layout) && error("$path is not a dataset")
    layout[1] == 3 || error("Unsupported HDF5 layout version $(layout[1])")
    out = Tuple{Int,Int}[]
    if layout[2] == 1        # contiguous
        addr = u64(layout, 2)
        addr == UNDEFINED || push!(out, (Int(addr), Int(u64(layout, 10))))
    elseif layout[2] == 2    # chunked
        key = 8 + 8 * Int(layout[3])
        function node(a)
            b = bytes(f, a, 24 + 64 * (key + 8) + key)
            signature(b, "TREE")
            asyncmap(0:u16(b, 6)-1) do i
                o = 24 + i * (key + 8)
                child = u64(b, o + key)
                b[6] > 0 ? node(child) : push!(out, (Int(child), u32(b, o)))
            end
            return
        end
        root = u64(layout, 3)
        root == UNDEFINED || node(root)
    end                      # compact data is in the header itself
    return out
end

# ─── Granules ─────────────────────────────────────────────────────────────────

variables(product, id) = product == "ATL08" ? ATL08Archive.atl08_archive_variables() :
                           GEDIArchive.gedi_archive_variables(granule(id))

function gedi_ranges(f::RangeFile, paths)
    beams = filter(startswith("BEAM"), collect(keys(links(f, object(f, "/")))))
    all = [b * "/" * p for b in beams for p in paths]
    isempty(all) && return Tuple{Int,Int}[]
    return reduce(vcat, asyncmap(p -> data_ranges(f, p), all; ntasks = length(all)))
end

"""
Fetch the global heaps, which hold the references between variables and dimensions, and
aren't at the front of the file. Attributes refer to them as (length, address, index), so
look for such an address, and only accept a heap (GCOL signature) there.
"""
function fetch_global_heaps(f::RangeFile, front)
    count = Dict{UInt64,Int}()
    GC.@preserve front begin
        p = pointer(front)
        for i in 0:length(front)-16
            n = ltoh(unsafe_load(Ptr{UInt32}(p + i)))
            1 <= n <= 4096 || continue
            addr = ltoh(unsafe_load(Ptr{UInt64}(p + i + 4)))
            length(front) <= addr < f.size - 16 || continue
            index = ltoh(unsafe_load(Ptr{UInt32}(p + i + 12)))
            1 <= index <= 65535 || continue
            count[addr] = get(count, addr, 0) + 1
        end
    end
    # Every variable refers to a heap, so its address occurs often.
    candidates = first(sort!([a for (a, n) in count if n >= 10]; by = a -> -count[a]), 8)
    asyncmap(candidates) do a
        b = bytes(f, a, 16)
        b[1:4] == codeunits("GCOL") && bytes(f, a, u64(b, 8))
    end
    return
end

function atl08_ranges(f::RangeFile, path, paths)
    front = bytes(f, 0, min(FRONT, f.size))
    fetch_global_heaps(f, front)
    flush(f.io)
    return HDF5.h5open(path, "r") do h
        tracks = filter(t -> startswith(t, "gt") && haskey(h[t], "land_segments"), keys(h))
        all = vcat([t * "/" * p for t in tracks for p in paths], ["ancillary_data/atlas_sdp_gps_epoch"])
        out = Tuple{Int,Int}[]
        for p in all
            d = h[p]
            if HDF5.API.h5d_get_offset(d) != UNDEFINED    # contiguous
                push!(out, (Int(HDF5.API.h5d_get_offset(d)), Int(HDF5.API.h5d_get_storage_size(d))))
                continue
            end
            HDF5.get_create_properties(d).layout == :chunked || continue    # compact, or without data
            for i in 0:HDF5.API.h5d_get_num_chunks(d, HDF5.API.H5S_ALL)-1
                c = HDF5.API.h5d_get_chunk_info(d, i)
                push!(out, (Int(c.addr), Int(c.size)))
            end
        end
        out
    end
end

"""
    fetch_granule(client, url, path) -> path

Write a sparse copy of the granule at `url` to `path`, with only the data that the archive
needs. It is written to `path.part` and renamed when complete.
"""
function fetch_granule(c::Client, url, path)
    id = basename(url)
    product = product_of(id)
    part = path * ".part"
    f = RangeFile(c, url, part; n = product == "ATL08" ? FRONT : BLOCK)
    try
        paths = unique(v.path for v in variables(product, id))
        ranges = product == "ATL08" ? atl08_ranges(f, part, paths) : gedi_ranges(f, paths)
        fetch_data(f, ranges)
    finally
        close(f.io)
    end
    mv(part, path; force = true)
    return path
end

# ─── Command line ─────────────────────────────────────────────────────────────

"""Whether two builds are the same: all columns with their types, and the metadata."""
function same_build(a, b)
    names(a.df) == names(b.df) && eltype.(eachcol(a.df)) == eltype.(eachcol(b.df)) || return false
    return isequal(a.df, b.df) && isequal(a.table_meta, b.table_meta) && isequal(a.col_meta, b.col_meta)
end

function build(product, path)
    p = PRODUCTS[product]
    return p.archive.has_data(path) ? p.build(path) : empty_build(product, path)
end

function bench(product; n = 4, granules = 16, requests = 128, connections = 8, seed = 1, order = "range,full", dir = mktempdir())
    df = read_granules(archive_dir(product))
    todo = df[Random.randperm(Random.Xoshiro(seed), nrow(df))[1:n], :]
    # New folders, so nothing is left from an earlier run.
    dirs = Dict(m => mktempdir(dir; prefix = "$product-$m-") for m in ("range", "full"))
    ok = trues(n)
    for m in split(order, ',')
        c = Client(; requests, connections)
        t = @elapsed if m == "range"
            asyncmap(1:n; ntasks = granules) do i
                try
                    fetch_granule(c, todo.url[i], joinpath(dirs[m], todo.id[i]))
                catch e
                    ok[i] = false
                    println("  FAILED ", todo.id[i], ": ", oneline(e))
                end
            end
        else
            jobs = [(; path = joinpath(dirs[m], r.id), r.url) for r in eachrow(todo)]
            ready = download_batch(jobs, dirs[m]; downloads = 8)
            foreach(i -> jobs[i] in ready || (ok[i] = false), 1:n)
        end
        mb = m == "range" ? c.nbytes[] / 1e6 : sum(filesize, readdir(dirs[m]; join = true); init = 0) / 1e6
        @printf("%s %-5s %d granules in %.1f s: %.1f MB, %d requests, %d retries, %.1f MB/s, %.2f s/granule\n",
            product, m, n, t, mb, m == "range" ? c.nrequests[] : n, c.nretries[], mb / t, t / n)
    end
    ("range" in split(order, ',') && "full" in split(order, ',')) || return all(ok)
    same = 0
    for i in findall(ok)
        # Some GEDI granules can't be built from the full file either.
        a, b = map(("range", "full")) do m
            try
                build(product, joinpath(dirs[m], todo.id[i]))
            catch e
                oneline(e)
            end
        end
        if a isa String || b isa String
            println("  CAN'T BUILD ", todo.id[i], "\n    range: ", a isa String ? a : "ok", "\n    full:  ", b isa String ? b : "ok")
            same += isequal(a, b)
        elseif same_build(a, b)
            same += 1
        else
            println("  DIFFERENT ", todo.id[i])
        end
    end
    println("$product: $same of $n granules give the same result")
    return same == n
end

function range_main(args)
    usage = "usage: range_read.jl get <product> <granule id> [<out.h5>] or range_read.jl bench <product> [--key=value...]"
    length(args) >= 2 || (println(usage); return)
    product = check_product(args[2])
    if args[1] == "get" && length(args) >= 3
        df = read_granules(archive_dir(product))
        i = findfirst(==(args[3]), df.id)
        isnothing(i) && error("$(args[3]) is not in $(granules_file(archive_dir(product)))")
        out = length(args) >= 4 ? args[4] : joinpath(mkpath(download_dir(product)), args[3])
        c = Client()
        t = @elapsed fetch_granule(c, df.url[i], out)
        @printf("%s: %.1f MB of %.1f MB, %d requests, %.1f s\n", out, c.nbytes[] / 1e6, filesize(out) / 1e6, c.nrequests[], t)
    elseif args[1] == "bench"
        o = options(args[3:end])
        int(k, d) = parse(Int, get(o, k, string(d)))
        kw = haskey(o, "dir") ? (; dir = o["dir"]) : (;)
        ok = bench(product; n = int("n", 4), granules = int("granules", 16), requests = int("requests", 128),
            connections = int("connections", 8), seed = int("seed", 1), order = get(o, "order", "range,full"), kw...)
        ok || exit(1)
    else
        println(usage)
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && range_main(ARGS)
