## v0.5.2

### New features
- GEDI L2A version 3 (released 2026). `granule`, `table`, `points`, `GEDI.Quality` and `search` work with version 3 files:
  - the `quality` column reads `l2a_quality_flag_rel3`, which replaces the version 2 `quality_flag`;
  - `GEDI.Quality` reads `l2_algrunflag` for the selected-algorithm checks, because version 3 has algorithm setting groups 1, 2, 5 and 10 instead of 1–6;
  - `gedi_l2a_canopy_variables(; version)` takes the product version, as in `gedi_l2a_canopy_variables(version = 3)`, or a granule (`gedi_l2a_canopy_variables(g)`) for its version, to pick the right quality flag.
- `gedi_version`, `gedi_algorithms` and `gedi_quality_path` describe the layout of a GEDI granule. `gedi_quality_path` also takes a product version.
- `footprint(g)` returns the footprint of a granule as a `GeoInterface.MultiPolygon` of `[lon, lat]` points (EPSG:4326), or `nothing` if the granule has none. For a granule from `search`, these are the polygons of CMR in `g.polygons`, which keeps the `[lat, lon]` order of CMR (#118). For a local ICESat-2 granule, where `g.polygons` is empty, it reads the bounding polygons in `orbit_info` of the file. GEDI and ICESat files have no footprint, so for these it returns the bounding box (`GeoInterface.extent(g)`) as a polygon, with a warning (#120).
- `ToLongitude180()` shifts longitudes from 0°–360° to −180°–180°, as an operation (`table(g) |> ToLongitude180()`) or as the transform of a `Variable`. ICESat files store longitude from 0° to 360°, and `table(g)` gives it as stored. `points(g)` shifted it only with a `bbox`. Shift it before `InExtent` with negative longitudes.
- `table(g; attributes)` takes the attributes to read as columns, as `variables` does for the datasets. The default is `default_attributes(g)`. The group of an attribute is relative to the track group, like a variable path, and a group that starts with `/` is used as written.
- With Makie loaded, `plot(t)` gives a 3D plot of a granule, of the result of `table(g)`, or of the result of an operation, such as `plot(table(g) |> ICESat2.Quality())`. `plot!(ax, t)` adds the plot to an existing axis. The keywords are `color` (a column name, or a color such as `:red`), `step`, `tracks` and `zscale`, and the keywords of Makie's `scatter` also work.
- `Extent` is re-exported, so `search(...; extent = Extent(...))` works without adding Extents.jl (#117).
- `Variable`, `Attribute` and the transforms `ToDateTime`, `ToDateTimeConst`, `ToBool`, `InvertBool`, `SliceRow` and `ExpandDims` are exported, and have docstrings (#121).
- `Join` is a new kind of operation, next to `Filter` and `Transform`. A join adds columns from another granule and keeps all rows. It needs all rows of each track, so it comes first in a pipe on `table(g)`, before filters and transforms.
- `ICESat2.Classify(atl08)` is a join that adds the `classification` column to an ATL03 table, as in `table(atl03) |> ICESat2.Classify(atl08) |> DataFrame`. The classes have the names in the ATL08 file: "noise", "ground", "canopy" and "top_of_canopy". A photon without a class is `missing`. The column has the metadata of `classed_pc_flag` in the ATL08 file. Without `atl08`, it uses the ATL08 granule that `convert(:ATL08, g)` gives.

### Changed
- `search(:GEDI, ...)` returns GEDI version 3 granules by default; pass `version = 2` for version 2.
- A transform in a pipe changes the column metadata of the columns that it changes. It adds a sentence to their `description`. `ToEGM2008` also sets the `standard_name` of `height` to "height_above_geoid", and `ToLongitude180` sets the `valid_min` and `valid_max` of `longitude` to −180 and 180. Before, the column metadata was always the metadata in the file.

### Deprecated
- `points(g)`, and using a granule as a table (`DataFrame(g)`), which calls `points`. Use `table(g)` and `DataFrame(table(g))`; see the migration guide.
- `gedi_l2a_canopy_variables()` without a version. Pass the product version or the granule, as in `gedi_l2a_canopy_variables(version = 3)` or `gedi_l2a_canopy_variables(g)`. Without them it still returns the version 2 variables.
- `classify(atl03, atl08)`. Use `table(atl03) |> ICESat2.Classify(atl08)`; see the migration guide.

### Fixed
- The README and docs examples ran only with Extents.jl and DataFrames.jl added to the environment, and the README added a variable from the dataset `h_te_slope`, which doesn't exist; the ATL08 dataset is `land_segments/terrain/terrain_slope` (#117, #121).
- `points(g)` for ATL08 version 7 failed with a `TypeError`, because version 7 stores `terrain_flg` and `ph_removal_flag` as `UInt8`.
- The tests use version 7 ICESat-2 granules, and test that version 6 ATL03 and ATL08 granules still read.
- `table(g)` ignored the transforms of `default_attributes`, and read the attributes of the first track for all tracks, so `strong_beam` and `detector_id` were the same for every beam. The `strong_beam` column is now a `Bool` and the ICESat-2 `detector_id` column an `Int8`, as documented and as `points` returns them, not the `String` of the HDF5 attribute.
- `search(:GEDI, ...; id = ...)` found no version 3 granules, because CMR keeps the `.h5` extension in version 3 producer ids.
- `points(g::GEDI_Granule; filtered = true)` ignored `rx_algrunflag`, and could keep shots whose selected algorithm it did not read.
- `netrc!` replaces an existing entry for `urs.earthdata.nasa.gov`, so you can run it again to correct a username or password. Before, it added a second entry, and the old entry stayed in the file. `netrc!` now makes the file readable only by you (permissions `600`), keeps comments, and gives an `ArgumentError` for a username or password with whitespace. It uses `netrc!` of EarthData.jl, which is a new dependency.
- `explore` says how to select a dataset when you press Enter without a selection.
- `explore` left the file it opened open when you cancelled with Ctrl-C or when the selection failed. It now closes the file.
- `H5Table` failed on an attribute without a group, such as `Attribute(name, attribute)` or `name => "/attribute"`. It now reads such an attribute from the root group.
- `classify` for ATL03 failed when the ATL08 granule had no signal photon classification for a track. It now leaves out those tracks, with a warning. Spatial subsets from NASA Harmony, with `_subsetted` in the file name, work with `granule`, `info` and `classify`.
- `explore("file.h5")` failed with a `MethodError` after `using SpaceAltimetry`, because SpaceAltimetry defined its own `explore` for granules instead of adding methods to the `explore` of `H5Tables`.
- The docs explain how to create a NASA Earthdata account, what granules and tracks are, how to search by date, the canopy height variants, and the operations. The mission pages give the data period and the latitudes of each mission. The "Topics" section is now called "Background". The guides link to the docstrings in the reference, which now also covers `Operation`, `Filter`, `Transform`, `filter`/`map` on tables, `H5Table`, `PartitionedH5Table`, `default_variables`, `default_tracks` and `default_attributes`.

## v0.5.1

### Fixed
- Rename the Makie extension file to `ext/SpaceAltimetryMakieExt.jl` to match its `[extensions]` entry. In v0.5.0, loading SpaceAltimetry together with Makie failed with `Missing source file for ... SpaceAltimetryMakieExt` (#112).

## v0.5.0

### New features
- Composable operations on tables: `Filter` and `Transform` types that can be chained lazily with `|>` (e.g. `table(g) |> ICESat.Quality() |> InExtent(ext) |> DataFrame`), so the required HDF5 columns are read in one pass. The eager form `filter(op, t)` and `map(op, t)` also works.
- Generic operations: `ToEGM2008` (geoid conversion) and `InExtent(extent)`.
- Operations for a single mission live in exported mission modules (#107):
  - `ICESat.Quality`, `ICESat.SaturationCorrect` and `ICESat.TopexToWGS84`
  - `ICESat2.Quality` for ATL03, ATL06 and ATL08
  - `GEDI.Quality` (the full L2A composite quality filter) and `GEDI.Sensitivity([gt=0.9])`
- New `H5Table` system: generic, lazy HDF5-to-table reader that handles dimension flattening, nodata masking (`missing`), and transforms automatically.
- `explore(granule)` opens an interactive terminal browser for inspecting HDF5 contents and selecting variables.
- `table(g; variables=)` keyword allows reading custom variable sets instead of only the built-in defaults.
- `table(g; tracks=)` keyword for filtering specific beams/tracks.
- Variables now support transforms: `ToDateTime`, `ToBool`, `InvertBool`, `SliceRow`.
- Attributes (track-level metadata like `strong_beam`, `detector_id`) are now included as constant columns.
- Pre-built alternative schemas: `atl08_canopy_variables()`, `gedi_l2a_canopy_variables()`.
- Documentation rewrite following the Diátaxis framework (tutorials, guides, topics, reference).

### Breaking
- The package is renamed from SpaceLiDAR to **SpaceAltimetry** and has a new UUID (#105). Install it with `Pkg.add("SpaceAltimetry")` and load it with `using SpaceAltimetry`. `SpaceLiDAR` is still exported as an alias of the module, so code that qualifies names as `SpaceLiDAR.xxx` keeps working.
- `table(granule)` is now the recommended interface; `points()` remains available for compatibility (see migration guide).
- Fill values are now `missing` instead of `NaN`.
- Removed deprecated `granule_from_file` (use `granule`) and `granules_from_folder` (use `granules`).
- Removed deprecated `find` (use `search`).
- Removed deprecated `write_granule_urls!` (use `write_urls`).
- Removed the deprecated `bbox` keyword on `search`; use `extent` instead.
- `points`/`lines` no longer accept a `NamedTuple` for `bbox`; pass an `Extents.Extent` (e.g. `convert(Extent, (min_x=..., min_y=..., max_x=..., max_y=...))`).

### Changed
- Column types resolved at read time via transforms (e.g., `delta_time` becomes `DateTime`).
- All products now use the shared `H5Table` infrastructure instead of per-product hardcoded readers.
- CI dependency bumps (actions/checkout v7, codecov-action v7, julia-actions/setup-julia v3, julia-actions/cache v3).

## v0.4.2

### Fixed
- Fix `download!` to create directories and normalize paths (#95).
- Update Makie compat to 0.24 (#93).
- Bump CategoricalArrays compat to 1.
- CI dependency bumps (actions/checkout v6, stefanzweifel/git-auto-commit-action v7).

## v0.4.1

### Fixed
- Fix ICESat-2 search after data migration to EarthData Cloud.

## v0.4.0

### New features
- New types `Table` and `PartitionedTable`, which support the Tables.jl interface. This prevents allocating code like `reduce(vcat, DataFrame.(points(granule)))` to get a DataFrame. You can now just call `DataFrame(table)`.
- Reduced allocations in retrieving point data.
- Introduced `before` and `after` keywords in `search`, to search by date(ranges).
- `sync` utility with aria2c for incremental folder updates.
- Makie extension for plotting (`plot(granules)`).
- `search(granule, :OtherProduct)` for cross-product granule lookup.
- `id` keyword in `search` for fetching specific granules.

### Fixed
- Empty (filtered) granules could result in `Vector{BitVector}` columns, which have been changed to `Vector{Bool}`.
- GEDI search after migration to LPCLOUD.

### Breaking
- `points` now return either a `Table` or a `PartitionedTable` instead of `NamedTuple` or `Vector{NamedTuple}`. The old behaviour can be regained by calling `parent` on these tables.
- Removed `number_of_returns` and `return_number` from ICESat-2 ATL08 canopy output.

### Deprecated
- Renamed `granule_from_file` to `granule`
- Renamed `granules_from_file` to `granules`
- Renamed `write_granule_urls!` to `write_urls`

### Changed
- Most of the search functionality has been moved out to the more generic [EarthData.jl](https://github.com/evetion/EarthData.jl).
- Updated ICESat-2 from version 5 to version 6.


## v0.3.0

- GeoInterface, Extents support
- Bounding box using Extent subsetting on all `points` functions
- `find` renamed to `search`
- `search` now takes the `product` as a `Symbol` and accepts a `s3::Bool` parameter.
- Stricter checking of arguments in `search`
- MultiPolygon extents of granules are now returned in the `polygons` field in granules from `search`.
- Removed `bbox` field on granules.
- `download(granule)` now works on AWS S3 urls
- `donwload(granule)` now creates temporary files and renames after successful download
- ICESat-2 ATL08 v5 `points` function now supports 20 m resolution by passing `highres::Bool` parameter.

## v0.2.2
- Fixed ICESat-2 download (please remove `n5eil01u.ecs.nsidc.org` from your `.netrc` file)
- Linked to [Zenodo](https://zenodo.org/badge/latestdoi/241095197) for DOI citations

## v0.2.1
- Unified `bounds` of granules
- Fixed `getcoord` for `Point` and added `Point(x, y, z)` constructor
- Updated utils to make use of DataFrames with correct column names

## v0.2.0

!!! warning
    This is a **breaking** release

- Many of the column names have changed to be more descriptive.
- Documentation and docstring improvements.
- Tables support, you can now do `DataFrame(granule)`, without having to call `points(granule)`.
- Memory use improvements, by using SentinelArray of FillArray under the hood.
- Dropped S3, GeoArrays and LAS/LAZ support.
- Added GeoInterface support for lines/points and dropped GeoDataFrames
- Expanded test coverage.

## v0.1.6
- Support for ICESat GLAH06 by [alex-s-gardner](https://github.com/alex-s-gardner) :+1::tada:

## v0.1.5
- Support for ICESat-2 ATL06
- Update search to use v5 for ICESat-2 by default

## v0.1.4
- Compatibility fixes

## v0.1.3
- Added interpolation for GeoArrays
- Added FOSS4G notebook
