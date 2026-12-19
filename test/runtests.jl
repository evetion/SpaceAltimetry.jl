using SpaceAltimetry
using Test
using Aqua
using ExplicitImports
using Dates
using Distances
import Downloads
using Random
using DataFrames
using Tables
using Proj
using Documenter
using Extents
using GeoInterface
using CategoricalArrays
using DataAPI
using GeoFormatTypes
using HDF5

const rng = MersenneTwister(54321)
const SL = SpaceAltimetry

@static if Sys.isapple()
    using MozillaCACerts_jll
    ENV["CURL_CA_BUNDLE"] = MozillaCACerts_jll.cacert
end

# ensure test data is present
testdir = @__DIR__
datadir = joinpath(testdir, "data")
isdir(datadir) || mkdir(datadir)
SpaceAltimetry.load_dotenv()  # get earthdata credentials for local testing

function download_artifact(version, source_filename)
    local_path = joinpath(datadir, source_filename)
    url = "https://github.com/evetion/SpaceLiDAR-artifacts/releases/download/v$version/$source_filename"
    isfile(local_path) || Downloads.download(url, local_path)
    return local_path
end

ATL03_fn = download_artifact(v"0.4", "ATL03_20201121151145_08920913_007_01.h5")
ATL06_fn = download_artifact(v"0.4", "ATL06_20220404104324_01881512_007_01.h5")
ATL08_fn = download_artifact(v"0.4", "ATL08_20201121151145_08920913_007_01.h5")
ATL12_fn = download_artifact(v"0.4", "ATL12_20220404110409_01891501_007_02.h5")
# Version 6 of the ATL03 and ATL08 granules above, to test that older files still read
ATL03v6_fn = download_artifact(v"0.3", "ATL03_20201121151145_08920913_006_01.h5")
ATL08v6_fn = download_artifact(v"0.3", "ATL08_20201121151145_08920913_006_01.h5")
GEDI02_fn = download_artifact(v"0.1", "GEDI02_A_2019242104318_O04046_01_T02343_02_003_02_V002.h5")
# Subset (two beams, 52–53°N 6–7°E) of a version 3 granule; see test/make_gedi_v3_subset.jl
GEDI02v3_fn = download_artifact(v"0.4", "GEDI02_A_2020257225350_O09946_02_T08506_02_004_02_V003.h5")
GLAH14_fn = download_artifact(v"0.1", "GLAH14_634_1102_001_0071_0_01_0001.H5")
GLAH06_fn = download_artifact(v"0.1", "GLAH06_634_2131_002_0084_4_01_0001.H5")

empty_bbox = (min_x = 0.0, min_y = 0.0, max_x = 0.0, max_y = 0.0)
empty_extent = convert(Extent, empty_bbox)

@testset "SpaceAltimetry.jl" begin
    @testset "Aqua" begin
        Aqua.test_all(
            SpaceAltimetry;
            deps_compat = (; check_extras = false),
            piracies = (; treat_as_own = [Extents.Extent]),
            # Aqua >= 0.8.17 errors on dependencies without a Project.toml, and
            # SymDict (via AWSS3) only has a REQUIRE file. Remove once
            # JuliaTesting/Aqua.jl#404 or JuliaCloud/SymDict.jl#11 is released;
            # this then becomes an "Unexpected Pass" error.
            persistent_tasks = (; broken = true),
        )
    end
    @testset "ExplicitImports" begin
        # The public-ness and ownership checks are disabled because the package
        # necessarily relies on non-public / re-exported API of its dependencies
        # (e.g. HDF5.API low-level calls, Tables/DataAPI interface functions,
        # Proj and TerminalMenus internals, TableOperations.joinpartitions,
        # AWSS3/Downloads.Curl re-exports). The remaining four checks (implicit
        # imports, stale imports, explicit-import ownership, self-qualified
        # accesses) are enforced.
        test_explicit_imports(
            SpaceAltimetry;
            all_explicit_imports_are_public = false,
            all_qualified_accesses_via_owners = false,
            all_qualified_accesses_are_public = false,
        )
    end
    include("sl.jl")
    include("h5table.jl")
end
