# Downloading

## Credentials

You need a free NASA Earthdata Login account to download data. You can
search without an account.

1. Go to [urs.earthdata.nasa.gov](https://urs.earthdata.nasa.gov) and select Register to create an account.
2. In Julia, save your username and password:

    ```julia
    using SpaceAltimetry
    netrc!("your_username", "your_password")
    ```

[`netrc!`](@ref) writes this line to the file `.netrc` in your home folder. On
Windows, an existing `_netrc` file is used when there is no `.netrc`:

```
machine urs.earthdata.nasa.gov login your_username password your_password
```

[`download!`](@ref) and [`sync`](@ref) read your username and password from this file. The
file holds your password as plain text, so `netrc!` makes the file readable only
by you, the same as `chmod 600 ~/.netrc`. If you make a mistake, run `netrc!`
again. It replaces the entry for `urs.earthdata.nasa.gov` and keeps the other
lines of the file. A `.netrc` file cannot hold a password with spaces, so
`netrc!` gives an error for one.

## Quick download

For a single granule, `download!` fetches from the URL and stores locally:

```julia
using SpaceAltimetry

vietnam = Extent(X=(102.0, 107.0), Y=(8.0, 12.0))

g = search(:ICESat2, :ATL08; extent=vietnam)[1]
download!(g, "data/")
g.url  # now points to "data/ATL08_..."
```

## Search by date

[`search`](@ref) returns the granules of the whole mission. Use `after` and `before`
to get only the granules of a period:

```julia
using Dates

gs = search(:ICESat2, :ATL08; extent=vietnam,
    after=DateTime(2020, 1, 1), before=DateTime(2021, 1, 1))
```

For ICESat-2 and GEDI, `info(g).date` gives the start time of granule `g`.
After you read a granule, the `datetime` column gives the time of each
measurement. See [Track filtering](tracks.md) for what a granule holds.

## Batch downloads with aria2c

When downloading multiple granules, SpaceAltimetry automatically uses
[aria2c](https://aria2.github.io/) for parallel, resumable downloads:

```julia
granules = search(:ICESat2, :ATL08; extent=vietnam)
download!(granules, "data/")
```

This writes a temporary URL list and calls `aria2c -c` (continue/resume).
No manual setup needed — aria2c is bundled via `Aria2_jll`.

## Exporting URL lists

If you prefer to download externally (e.g., with wget or a download manager),
write the URLs to a file with [`write_urls`](@ref SpaceAltimetry.write_urls):

```julia
granules = search(:ICESat2, :ATL08; extent=vietnam)
SpaceAltimetry.write_urls("urls.txt", granules)
```

Then use any tool:
```bash
aria2c -c -i urls.txt -d data/
```

## Loading local granules

Once downloaded, load from disk:

```julia
# Single file — auto-detects mission and product from filename
g = granule("data/ATL08_20201121151145_08920913_007_01.h5")

# All .h5 files in a folder
gs = granules("data/")
```

Files with `.aria2` suffixes (incomplete downloads) are automatically skipped.

## Syncing a folder

`sync` checks what you already have and downloads only new granules:

```julia
# Sync all products found in folder (downloads newer granules)
sync("data/")

# Sync a specific product
sync(:ATL08, "data/")

# Restrict sync to an extent
sync("data/"; extent=vietnam)
```

How it works:

1. Scans the folder for existing granules
2. Finds the latest date among them
3. Searches NASA CMR for granules *after* that date
4. Downloads only the new ones

To force a full re-check (not just newer):

```julia
sync("data/", true)  # all=true
```

## Incremental update pattern

A common workflow for keeping a local mirror up to date:

```julia
using SpaceAltimetry

folder = "/data/icesat2/atl08/"
vietnam = Extent(X=(102.0, 107.0), Y=(8.0, 12.0))

# First time: search and download everything
granules = search(:ICESat2, :ATL08; extent=vietnam)
download!(granules, folder)

# Later: just sync — only fetches what's new
sync(folder; extent=vietnam)
```
