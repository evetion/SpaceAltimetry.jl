using Documenter, SpaceAltimetry
using DocumenterMarkdown
import Downloads

dir = @__DIR__
cp(joinpath(dir, "../CONTRIBUTING.md"), joinpath(dir, "src/CONTRIBUTING.md"); force = true)

# The `@example` blocks run in a temporary folder that holds an ATL08 test granule,
# so the examples can read it and the granule does not end up in the built site.
workdir = mktempdir()
atl08 = "ATL08_20201121151145_08920913_007_01.h5"
Downloads.download(
    "https://github.com/evetion/SpaceLiDAR-artifacts/releases/download/v0.4.0/$atl08",
    joinpath(workdir, atl08),
)

makedocs(;
    modules = [
        SpaceAltimetry,
        SpaceAltimetry.ICESat,
        SpaceAltimetry.ICESat2,
        SpaceAltimetry.GEDI,
    ],
    format = Markdown(),
    repo = "https://github.com/evetion/SpaceAltimetry.jl/blob/{commit}{path}#L{line}",
    sitename = "SpaceAltimetry.jl",
    authors = "Maarten Pronk, Deltares",
    doctest = false,
    checkdocs = :exports,
    workdir = workdir,
)

deploydocs(;
    repo = "github.com/evetion/SpaceAltimetry.jl",
    deps = Deps.pip("mkdocs-material", "pygments", "python-markdown-math", "mkdocs-autorefs"),
    make = () -> run(`mkdocs build`),
    versions = ["stable" => "v^", "v#.#.#", "dev" => "dev"],
    target = "site",
)
