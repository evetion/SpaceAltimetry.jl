# Archive

Scripts to archive ICESat-2 ATL08 (v007) and GEDI L2A (v003) granules as GeoParquet 2.0
files, split into 1x1 degree tiles. The archive keeps the native data without quality
filtering, so the downloaded `.h5` files are removed after tiling.

- `archive_atl08.jl` and `archive_gedi.jl` turn one granule into one Parquet file and
  describe the columns.
- `tile.jl` searches the granules, downloads them with aria2c and writes each granule
  into the tiles it crosses.

## Requirements

- `julia` on the PATH (the Manifest is for Julia 1.13) and [pixi](https://pixi.sh).
- `aria2c` on the PATH (e.g. `dnf install aria2`, `brew install aria2`). Without it the
  aria2c of Aria2_jll is used, which can't start with Julia 1.13
  (`OSSL_PROVIDER_load 'legacy' failed`).
- A NASA Earthdata login in `~/.netrc`; aria2c reads it. Create it with
  `SpaceAltimetry.netrc!(username, password)`.

## What to run, in order

Choose where the tiles go and where the downloads go. Use different disks if possible:
the downloads are written once, read once and removed, and the tiles are written once.

```sh
export ARCHIVE_DIR=/mnt/RS4/archive     # default: ./data/archive
export DOWNLOAD_DIR=/mnt/RS3/download   # default: ./data/download
```

1. Install the Julia packages, once:

   ```sh
   pixi run instantiate
   ```

2. Search all granules of a product, which writes `$ARCHIVE_DIR/<product>/granules.gpkg`
   with the id, url and footprint of each granule. The product is `ATL08` or `GEDI02_A`.
   Give an extent (`minx,miny,maxx,maxy`) to search a region only.

   ```sh
   pixi run search ATL08
   pixi run search GEDI02_A 4,52,5,53
   ```

3. Download and tile everything that is not done yet. Stop it at any time (Ctrl-C or
   `kill`); running it again continues where it stopped. After a hard stop (`kill -9`,
   out of memory, power loss) the lock `run.pid` stays, and the next run can start one
   minute later. ATL08 and GEDI02_A can run at the same time, in two terminals, with the
   same `ARCHIVE_DIR` and `DOWNLOAD_DIR`.

   ```sh
   pixi run tile ATL08
   pixi run tile GEDI02_A
   ```

   The arguments are positional: `pixi run tile <product> [workers] [threads] [batch] [downloads]`,
   with defaults 4 workers, 1 thread per worker, batches of 16 granules and 8 parallel
   downloads. For example `pixi run tile GEDI02_A 6 2 24 12`.

4. Check the progress, also while `tile` runs:

   ```sh
   pixi run status ATL08
   ```

5. To add new granules later, search again (step 2) and tile again (step 3). Granules in
   `done.txt` are not downloaded again.

To test on one local file, without changing `done.txt` and without removing the file:
`pixi run tile-file /path/to/ATL08_20201121151145_08920913_007_01.h5`. It writes to
`$ARCHIVE_DIR`, and takes the footprint from `granules.gpkg`, or else from NASA CMR.
The tasks `icesat` and `gedi` archive the test granules to a single Parquet file each.

## Output

```
$ARCHIVE_DIR/<product>/granules.gpkg               search result (layer `granules`)
$ARCHIVE_DIR/<product>/done.txt                    tiled granules: id, rows, tiles, empty tiles,
                                                   points outside the footprint, seconds, time
$ARCHIVE_DIR/<product>/errors.txt                  failed granules: id, time, error
$ARCHIVE_DIR/<product>/run.pid                     lock while `tile` runs
$ARCHIVE_DIR/<product>/N52E004/<granule>.parquet   the points of a granule in a tile
$DOWNLOAD_DIR/<product>/<granule>.h5               downloads, removed once tiled
```

Tiles are named after their lower-left corner, like the Copernicus DEM: `N52E004` holds
longitude 4 to 5 and latitude 52 to 53, `S07W079` holds longitude -79 to -78 and
latitude -7 to -6.

A granule writes a file to every tile that its footprint intersects. Tiles without
points get a valid GeoParquet file with zero rows, so each tile folder shows which
granules were checked, and `read_parquet('N52E004/*.parquet')` still works. The
footprint is the one from NASA CMR. Its edges are great circles, so they are densified
along great circles (GeometryOps `segmentize` with `Spherical()`) and cut at the
antimeridian before they are intersected with the tiles. Points that fall outside the
footprint tiles are still written, and counted in `done.txt`. If the footprint can't be
intersected (e.g. it crosses itself), the tiles of its outline are used, and a granule
without a footprint in CMR only writes the tiles with points.

Each file has the columns of `archive_atl08.jl` or `archive_gedi.jl`. The Parquet footer
has the granule metadata (`spacealtimetry:metadata`), the column descriptions
(`spacealtimetry:columns`), and the tile with its number of points and bounding box
(`spacealtimetry:archive`). A file without points only has the granule metadata and the
tile, to keep these many files small; the column descriptions are in any file with points.

## How `tile` works

`tile` downloads the next batch with aria2c while worker processes tile the current
batch. A granule is added to `done.txt` only after all its tile files are written, and
then its download is removed. Only `done.txt` says that a granule is complete: a stopped
run can leave some tile files of a granule, which the next run writes again.

A failed granule is written to `errors.txt` and the next run tries it again. Its
download is kept for that, unless the file is not HDF5 or the granule failed before;
then it is downloaded again. If a worker dies (e.g. out of memory), only its granule
fails, and a new worker takes its place.

Each tile file is written as `<granule>.parquet.tmp.<pid>` and then renamed, so a file
is either complete or not there. A hard stop can leave `.tmp.<pid>` files, which can be
removed.

Only the main process writes `done.txt` and `errors.txt`, one line at a time, and a lock
file (`run.pid`) stops a second `tile` of the same product. Different products use
different folders, so they don't share any files.

The speed is limited by the download and by the disks. More `workers` tile more granules
at the same time, more `downloads` download more files at the same time, and a larger
`batch` keeps more downloaded granules on disk before they are tiled.
