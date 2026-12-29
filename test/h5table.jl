using Test
using Tables
using HDF5
using DataFrames
using FoldingTrees: unfold!, fold!, Node, count_open_leaves, setcurrent!, isroot
using FoldingTrees: prev as ft_prev
import REPL
using REPL.TerminalMenus
using REPL.TerminalMenus: ARROW_LEFT, ARROW_RIGHT
using FoldingTrees: TreeMenu
using DataAPI: metadata, colmetadata
using SpaceAltimetry.H5Tables: H5Table, explore, get_dimensions, get_references,
    resolve_global_dims, is_dim_compatible, _h5read_attr,
    build_tree, resolve_children!, recompute_global!, update_compatibility!,
    ExplorerState, _set_selected!, _mark_groups!, expand_attrs!,
    auto_select_dims!, auto_select_refs!, reset_selection!, collect_selected,
    collect_selected_attrs, check_compatible,
    Variable, SliceRow, apply_transform_dims, resolve_var_dims, _pick_global_dims,
    _resolve_var_dims_cached!

@testset "H5Table" begin

    @testset "basic construction and metadata" begin
        h5open(ATL08_fn, "r") do h5
            table = H5Table(h5,
                vars = [
                    :longitude => "gt1l/land_segments/longitude",
                    :latitude => "gt1l/land_segments/latitude",
                    :brightness_flag => "gt1l/land_segments/brightness_flag",
                ],
                attrs = [:units => "gt1l/land_segments/latitude/units"],
                include_dimensions = true,
                include_references = true,
            )

            @test Tables.istable(table)
            @test :longitude in Tables.columnnames(table)
            @test :latitude in Tables.columnnames(table)
            @test :brightness_flag in Tables.columnnames(table)

            # metadata round-trips through DataFrame
            md = metadata(table)
            @test md isa AbstractDict
            cmd = colmetadata(table, :latitude)
            @test cmd isa AbstractDict
            @test !haskey(cmd, "DIMENSION_LIST")
            @test !haskey(cmd, "REFERENCE_LIST")
            cmd_idx = colmetadata(table, 1)
            @test cmd_idx isa AbstractDict
            @test !haskey(cmd_idx, "DIMENSION_LIST")
            @test !haskey(cmd_idx, "REFERENCE_LIST")

            df = DataFrame(table)
            @test metadata(df) == md
            @test colmetadata(df, :latitude) == cmd
        end
    end

    @testset "multi-dimensional flattening" begin
        # latitude_20m (5×960) with 1D latitude (960)
        # Expected: all columns flattened to 960*5 = 4800 rows
        h5open(ATL08_fn, "r") do h5
            table = H5Table(h5,
                vars = [
                    :latitude_20m => "gt1l/land_segments/latitude_20m",
                    :latitude => "gt1l/land_segments/latitude",
                ],
                include_dimensions = true,
            )

            @test nrow(table) == 4800

            lat20 = Tables.getcolumn(table, :latitude_20m)
            lat = Tables.getcolumn(table, :latitude)
            @test length(lat20) == 4800
            @test length(lat) == 4800

            # latitude repeated inner=5
            @test lat[1] == lat[2] == lat[3] == lat[4] == lat[5]
            # latitude_20m is not uniformly repeated
            @test lat20[1] != lat20[2] || lat20[1] != lat20[6]

            # delta_time auto-included as a dimension
            @test :delta_time in Tables.columnnames(table)
            dt = Tables.getcolumn(table, :delta_time)
            @test length(dt) == 4800
            @test dt[1] == dt[2] == dt[3] == dt[4] == dt[5]
        end
    end

    @testset "multi-dimensional flag variable" begin
        # subset_te_flag (5×960) has flag_values -1/0/1 and _FillValue 127,
        # so it becomes a categorical with `missing` for the fill values.
        h5open(ATL08_fn, "r") do h5
            path = "gt1l/land_segments/terrain/subset_te_flag"
            table = H5Table(h5,
                vars = [:subset_te_flag => path, :latitude => "gt1l/land_segments/latitude"],
                include_dimensions = true,
            )
            col = Tables.getcolumn(table, :subset_te_flag)
            raw = vec(read(h5[path]))
            @test col isa CategoricalVector
            @test length(col) == nrow(table) == length(raw)
            @test count(ismissing, col) == count(∉((-1, 0, 1)), raw)
            @test all(isequal.(col[raw .== 1], "terrain_photons_present_within_geosegment"))
        end
    end

    @testset "include_references" begin
        h5open(ATL08_fn, "r") do h5
            table = H5Table(h5,
                vars = [:delta_time => "gt1l/land_segments/delta_time"],
                include_dimensions = false,
                include_references = true,
            )
            cols = Tables.columnnames(table)

            @test :latitude in cols
            @test :longitude in cols
            @test :h_te_mean in cols
            # 2D vars in references trigger flattening to 4800
            @test nrow(table) == 4800
            @test length(Tables.getcolumn(table, :latitude)) == 4800
            @test length(Tables.getcolumn(table, :latitude_20m)) == 4800
        end
    end

    @testset "is_dim_compatible" begin
        h5open(ATL08_fn, "r") do h5
            gd, ds, _ = resolve_global_dims(h5, ["gt1l/land_segments/latitude_20m"])
            # latitude shares the delta_time dim → compatible
            @test is_dim_compatible(h5, gd, ds, "gt1l/land_segments/latitude")
            # delta_time is a dim scale in global_dims → compatible
            @test is_dim_compatible(h5, gd, ds, "gt1l/land_segments/delta_time")
        end
    end

    @testset "resolve_var_dims closes datasets" begin
        h5open(ATL08_fn, "r") do h5
            count_datasets() = HDF5.API.h5f_get_obj_count(h5.id, HDF5.API.H5F_OBJ_DATASET)
            before = count_datasets()

            resolve_var_dims(h5, "gt1l/land_segments/latitude_20m")
            @test count_datasets() == before

            resolve_var_dims(h5, "gt1l/land_segments/latitude")
            @test count_datasets() == before
        end

        h5open(GEDI02_fn, "r") do h5
            count_datasets() = HDF5.API.h5f_get_obj_count(h5.id, HDF5.API.H5F_OBJ_DATASET)
            before = count_datasets()

            resolve_var_dims(h5, "BEAM0000/elev_highestreturn")
            @test count_datasets() == before
        end
    end

    @testset "_pick_global_dims" begin
        @test _pick_global_dims([["segment", "photon"], ["photon"], String[]]) ==
              ["segment", "photon"]
        @test _pick_global_dims([["photon"], ["segment", "photon"]]) ==
              ["segment", "photon"]
        @test _pick_global_dims(Dict("a" => ["segment", "photon"], "b" => ["photon"])) ==
              ["segment", "photon"]
        @test_throws ArgumentError _pick_global_dims([["segment", "photon"], ["photon", "segment"]])
    end

    @testset "_resolve_var_dims_cached!" begin
        h5open(ATL03_fn, "r") do h5
            path = "gt1l/heights/signal_conf_ph"
            cache = Dict{String,Vector{String}}()
            dim_sizes = Dict{String,Int}()

            vdims1 = _resolve_var_dims_cached!(cache, dim_sizes, h5, path)
            vdims2 = _resolve_var_dims_cached!(cache, dim_sizes, h5, path)

            @test vdims1 === vdims2
            @test cache[path] === vdims1
            @test length(cache) == 1
            @test all(d -> haskey(dim_sizes, d), vdims1)
        end
    end

    @testset "_h5read_attr" begin
        h5open(ATL08_fn, "r") do h5
            # String attribute on a dataset (fallback path)
            val = _h5read_attr(h5, "gt1l/land_segments/latitude", "units")
            @test val == "degrees"

            # String attribute on a group (fallback path)
            val2 = _h5read_attr(h5, "gt1l", "atlas_beam_type")
            @test val2 isa AbstractString
            @test !isempty(val2)

            # Matches high-level API
            ref = HDF5.read_attribute(h5["gt1l"], "atlas_beam_type")
            @test val2 == ref

            # Typed primitive path (Float32 scalar)
            val3 = _h5read_attr(h5, "gt1l/land_segments/latitude", "valid_min", Float32)
            @test val3 isa Float32
            @test val3 == Float32(-90)

            # Typed matches untyped
            val4 = _h5read_attr(h5, "gt1l/land_segments/latitude", "valid_min")
            @test val3 == val4
        end
    end

    @testset "GEDI flattening" begin
        h5open(GEDI02_fn, "r") do h5
            @testset "rh (101×41946)" begin
                table = H5Table(h5,
                    vars = [:lat => "BEAM0000/lat_lowestmode", :rh => "BEAM0000/rh"],
                    include_dimensions = false,
                )
                @test nrow(table) == 101 * 41946
                lat = Tables.getcolumn(table, :lat)
                @test length(lat) == 101 * 41946
                @test lat[1] == lat[101]
            end

            @testset "elevs_allmodes (20×41946)" begin
                table = H5Table(h5,
                    vars = [:lat => "BEAM0000/lat_lowestmode", :elev => "BEAM0000/geolocation/elevs_allmodes_a1"],
                    include_dimensions = false,
                )
                @test nrow(table) == 20 * 41946
                lat = Tables.getcolumn(table, :lat)
                @test length(lat) == 20 * 41946
                @test lat[1] == lat[20]
            end

            @testset "1D only (no flattening)" begin
                table = H5Table(h5,
                    vars = [:lat => "BEAM0000/lat_lowestmode", :dt => "BEAM0000/delta_time"],
                    include_dimensions = false,
                )
                @test nrow(table) == 41946
            end
        end
    end

    @testset "SliceRow dim resolution" begin
        # signal_conf_ph is (5, N_photons): Julia axis 1 = surface_type (size 5),
        # Julia axis 2 = photon axis. SliceRow(row) → data[row, :] keeps axis 2.
        # The remaining photon axis must still participate in global dim resolution.
        h5open(ATL03_fn, "r") do h5
            path = "gt1l/heights/signal_conf_ph"
            vdims, vsizes = resolve_var_dims(h5, path)
            @test length(vdims) == 2
            photon_dim = vdims[2]
            n_photons = vsizes[photon_dim]

            # apply_transform_dims drops Julia axis 1 (the sliced axis)
            @test apply_transform_dims(SliceRow(1), vdims) == [photon_dim]
            # identity / default: dims unchanged
            @test apply_transform_dims(identity, vdims) == vdims

            # SliceRow var alone: nrow should be the photon dim length, not 1.
            t1 = H5Table(h5,
                vars = [Variable(:conf, path, Int8, SliceRow(1))],
            )
            @test nrow(t1) == n_photons
            @test length(Tables.getcolumn(t1, :conf)) == n_photons

            # SliceRow + sibling 1D var on the same photon axis: aligned, no inflation.
            t2 = H5Table(h5,
                vars = [
                    Variable(:dt, "gt1l/heights/delta_time", Float64),
                    Variable(:conf, path, Int8, SliceRow(1)),
                ],
            )
            @test nrow(t2) == n_photons
            @test length(Tables.getcolumn(t2, :dt)) == n_photons
            @test length(Tables.getcolumn(t2, :conf)) == n_photons
        end
    end

    @testset "explore internals" begin
        h5open(ATL08_fn, "r") do h5
            @testset "build_tree" begin
                root = build_tree(h5)
                @test root.data.label == basename(ATL08_fn)
                @test root.data.path == ""
                @test !root.data.is_dataset
                @test length(root.children) > 0
                # Should contain both datasets and groups
                has_group = any(!c.data.is_dataset for c in root.children)
                has_dataset = any(c.data.is_dataset for c in root.children)
                @test has_group
                @test has_dataset
                # Group labels end with "/"
                group_node = first(c for c in root.children if !c.data.is_dataset)
                @test endswith(group_node.data.label, "/")
            end

            @testset "resolve_children!" begin
                root = build_tree(h5)
                # Unfold to get access to gt1l/land_segments
                function find_node(node, path)
                    node.data.path == path && return node
                    for child in node.children
                        r = find_node(child, path)
                        !isnothing(r) && return r
                    end
                    nothing
                end
                # Unfold all
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                land = find_node(root, "gt1l/land_segments")
                @test !isnothing(land)
                resolve_children!(land, h5)
                # After resolve, datasets should have dims cached
                lat_node = find_node(root, "gt1l/land_segments/latitude")
                @test !isnothing(lat_node)
                @test !isnothing(lat_node.data.dims)
                @test !isnothing(lat_node.data.dim_sizes)
                @test length(lat_node.data.dims) > 0
            end

            @testset "selection and recompute" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                # Resolve all children first
                function resolve_all!(node, file)
                    resolve_children!(node, file)
                    for child in node.children
                        child.data.is_dataset || resolve_all!(child, file)
                    end
                end
                resolve_all!(root, h5)

                state = ExplorerState(false, false, String[], Dict{String,Int}())

                # Select latitude
                @test _set_selected!(root, "gt1l/land_segments/latitude", true)
                recompute_global!(state, root, h5)
                @test !isempty(state.global_dims)
                @test !isempty(state.dim_sizes)

                # Update compatibility
                update_compatibility!(root, state)

                # Mark groups
                _mark_groups!(root)

                # Reset
                reset_selection!(root, state)
                @test isempty(state.global_dims)
                @test isempty(collect_selected(root))
            end

            @testset "auto_select_dims!" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                auto_select_dims!(root, h5, "gt1l/land_segments/latitude")
                selected = collect_selected(root)
                # latitude has delta_time as dimension
                @test "gt1l/land_segments/delta_time" in selected
            end

            @testset "auto_select_refs!" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                auto_select_refs!(root, h5, "gt1l/land_segments/delta_time")
                selected = collect_selected(root)
                # delta_time references latitude, longitude, etc.
                @test "gt1l/land_segments/latitude" in selected
                @test "gt1l/land_segments/longitude" in selected
            end

            @testset "expand_attrs!" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                function find_node(node, path)
                    node.data.path == path && return node
                    for child in node.children
                        r = find_node(child, path)
                        !isnothing(r) && return r
                    end
                    nothing
                end
                lat_node = find_node(root, "gt1l/land_segments/latitude")
                @test isempty(lat_node.children)
                expand_attrs!(lat_node, h5)
                @test !isempty(lat_node.children)
                # All attr children should be marked is_attr
                @test all(c.data.is_attr for c in lat_node.children)
            end

            @testset "attribute selection" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                function find_node(node, path)
                    node.data.path == path && return node
                    for child in node.children
                        r = find_node(child, path)
                        !isnothing(r) && return r
                    end
                    nothing
                end

                # Expand attrs on a dataset
                lat_node = find_node(root, "gt1l/land_segments/latitude")
                expand_attrs!(lat_node, h5)
                @test !isempty(lat_node.children)

                # Initially no attrs selected
                @test isempty(collect_selected_attrs(root))

                # Select a compatible (non-internal) attribute
                units_node = findfirst(c -> c.data.compatible && contains(c.data.label, "units"), lat_node.children)
                @test !isnothing(units_node)
                attr_node = lat_node.children[units_node]
                @test attr_node.data.is_attr
                @test !attr_node.data.selected

                # Toggle selection
                attr_node.data.selected = true
                selected_attrs = collect_selected_attrs(root)
                @test length(selected_attrs) == 1
                @test first(selected_attrs).first == :units
                @test first(selected_attrs).second == "gt1l/land_segments/latitude/units"

                # Reset clears attribute selections too
                state = ExplorerState(false, false, String[], Dict{String,Int}())
                reset_selection!(root, state)
                @test isempty(collect_selected_attrs(root))

                # Deselect
                attr_node.data.selected = false
                @test isempty(collect_selected_attrs(root))

                # Internal attrs (compatible=false) should not be selectable
                internal_node = findfirst(c -> !c.data.compatible, lat_node.children)
                if !isnothing(internal_node)
                    inode = lat_node.children[internal_node]
                    @test !inode.data.compatible
                end
            end

            @testset "group attribute selection" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                function find_node(node, path)
                    node.data.path == path && return node
                    for child in node.children
                        r = find_node(child, path)
                        !isnothing(r) && return r
                    end
                    nothing
                end

                # Expand attrs on a group node
                gt1l_node = find_node(root, "gt1l")
                @test !isnothing(gt1l_node)
                expand_attrs!(gt1l_node, h5)
                # Should have attr children prepended
                attr_children = filter(c -> c.data.is_attr, gt1l_node.children)
                @test !isempty(attr_children)

                # Select a group attribute
                compatible_attr = findfirst(c -> c.data.is_attr && c.data.compatible, gt1l_node.children)
                @test !isnothing(compatible_attr)
                ga_node = gt1l_node.children[compatible_attr]
                ga_node.data.selected = true

                selected_attrs = collect_selected_attrs(root)
                @test length(selected_attrs) == 1
                @test startswith(string(first(selected_attrs).second), "gt1l/")

                # Calling expand_attrs! again should not duplicate
                n_before = count(c -> c.data.is_attr, gt1l_node.children)
                expand_attrs!(gt1l_node, h5)
                n_after = count(c -> c.data.is_attr, gt1l_node.children)
                @test n_before == n_after
            end

            @testset "attr selection preserved across close/open" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)

                function find_node(node, path)
                    node.data.path == path && return node
                    for child in node.children
                        r = find_node(child, path)
                        !isnothing(r) && return r
                    end
                    nothing
                end

                # Dataset: attrs persist through fold/unfold (children kept)
                lat_node = find_node(root, "gt1l/land_segments/latitude")
                expand_attrs!(lat_node, h5)
                units_idx = findfirst(c -> contains(c.data.label, "units"), lat_node.children)
                lat_node.children[units_idx].data.selected = true
                # Fold (simulates left arrow on dataset)
                fold!(lat_node)
                # Unfold (simulates 'a' to reopen)
                unfold!(lat_node)
                # Selection is preserved
                @test lat_node.children[units_idx].data.selected

                # Group: attrs removed/re-added with saved state
                saved = Set{String}()
                gt1l_node = find_node(root, "gt1l")
                expand_attrs!(gt1l_node, h5)
                compat_idx = findfirst(c -> c.data.is_attr && c.data.compatible, gt1l_node.children)
                ga_node = gt1l_node.children[compat_idx]
                ga_node.data.selected = true
                selected_path = ga_node.data.path
                # Save selection before removing (simulates 'a' close)
                for c in gt1l_node.children
                    c.data.is_attr && c.data.selected && push!(saved, c.data.path)
                end
                filter!(c -> !c.data.is_attr, gt1l_node.children)
                @test !any(c.data.is_attr for c in gt1l_node.children)
                # Re-expand (simulates 'a' open)
                expand_attrs!(gt1l_node, h5)
                for c in gt1l_node.children
                    c.data.is_attr && c.data.path in saved && (c.data.selected = true)
                end
                # Selection is restored
                restored = findfirst(c -> c.data.path == selected_path, gt1l_node.children)
                @test !isnothing(restored)
                @test gt1l_node.children[restored].data.selected
            end

            @testset "check_compatible" begin
                @test check_compatible(String[], ["a"])
                @test check_compatible(["a", "b"], ["a"])
                @test check_compatible(["a", "b"], ["a", "b"])
                @test check_compatible(["a"], ["a", "b"])
                @test !check_compatible(["a", "b"], ["b", "a"])
                @test !check_compatible(["a", "b", "c"], ["a", "c"])
            end

            @testset "cursor position after fold-parent (LEFT key)" begin
                root = build_tree(h5)
                function unfold_all!(node)
                    unfold!(node)
                    for child in node.children
                        child.data.is_dataset || unfold_all!(child)
                    end
                end
                unfold_all!(root)
                resolve_children!(root, h5)

                state = ExplorerState(false, false, String[], Dict{String,Int}())
                cursor_ref = Ref(1)

                # Mimics the keypress handler from select() - fold parent case
                function simulate_left!(menu, cursor_ref, root)
                    node = setcurrent!(menu, menu.cursoridx)
                    d = node.data
                    if root.foldchildren
                        unfold!(root)
                    end
                    if !node.foldchildren && !isempty(node.children)
                        if d.is_dataset
                            empty!(node.children)
                        end
                        fold!(node)
                    elseif !isroot(node)
                        parent = node.parent
                        if !isroot(parent) || parent === root
                            steps = 0
                            n = node
                            depth = menu.currentdepth
                            while n !== parent
                                n, depth = ft_prev(n, depth)
                                steps += 1
                                steps > 500 && break
                            end
                            if parent.data.is_dataset
                                empty!(parent.children)
                            end
                            fold!(parent)
                            menu.cursoridx -= steps
                            menu.current = parent
                            menu.currentidx = menu.cursoridx
                            menu.currentdepth = depth
                            cursor_ref[] = menu.cursoridx
                        end
                    end
                    if menu.dynamic
                        menu.pagesize = min(menu.maxsize, count_open_leaves(root))
                    end
                end

                # Simulate the printmenu step (what request() does after keypress)
                function simulate_printmenu!(menu, cursor_ref)
                    n_opts = max(1, TerminalMenus.numoptions(menu))
                    clamped = clamp(cursor_ref[], 1, n_opts)
                    menu.cursoridx = clamped
                    return clamped
                end

                menu = TreeMenu(root; pagesize = 19, dynamic = true, maxsize = 19, keypress = (m, i)->false)

                # Test: fold parent from a deep leaf
                cursor_ref[] = 30
                menu.cursoridx = 30
                setcurrent!(menu, 30)
                target_parent = menu.current.parent

                simulate_left!(menu, cursor_ref, root)
                displayed = simulate_printmenu!(menu, cursor_ref)

                @test menu.current === target_parent
                @test displayed == cursor_ref[]
                @test menu.cursoridx == cursor_ref[]

                # Test: consecutive LEFT presses (fold parent, then grandparent)
                unfold_all!(root)
                cursor_ref[] = 200
                menu.cursoridx = 200
                setcurrent!(menu, 200)
                parent1 = menu.current.parent
                grandparent = parent1.parent

                simulate_left!(menu, cursor_ref, root)
                simulate_printmenu!(menu, cursor_ref)
                @test menu.current === parent1

                simulate_left!(menu, cursor_ref, root)
                simulate_printmenu!(menu, cursor_ref)
                @test menu.current === grandparent
                @test cursor_ref[] == menu.cursoridx
            end
        end
    end
end

@testset "GranuleSource + Operations" begin
    using SpaceAltimetry.H5Tables: resolve_variable, source_metadata, h5handle

    @testset "provenance via GranuleSource" begin
        g = SL.granule(GLAH14_fn)
        t = SL.table(g)
        # granule info is merged into table metadata
        @test metadata(t, "id") == SL.id(g)
        @test "rgt" in metadatakeys(t)
        # provenance is recoverable and survives collect
        @test SL.granuleof(t) == g
        @test SL._granule(collect(t)) == g
    end

    @testset "close lazy tables" begin
        g = SL.granule(GLAH14_fn)
        t = SL.table(g)
        file = h5handle(getfield(t, :f))
        @test isopen(file)
        @test close(t) === nothing
        @test !isopen(file)
        @test close(t) === nothing

        g8 = SL.granule(ATL08_fn)
        pt = SL.table(g8; tracks = ["gt1l", "gt1r"])
        pfile = h5handle(getfield(pt.tables[1], :f))
        @test isopen(pfile)
        @test close(pt) === nothing
        @test !isopen(pfile)
        @test close(pt) === nothing
    end

    @testset "track without data" begin
        # A beam without land segments has a group with only `signal_photons`.
        mktempdir() do dir
            fn = cp(ATL08_fn, joinpath(dir, basename(ATL08_fn)))
            chmod(fn, 0o644)
            h5open(fn, "r+") do file
                HDF5.delete_object(file, "gt1l/land_segments")
            end
            g = SL.granule(fn)
            t = SL.table(g)
            full = SL.table(SL.granule(ATL08_fn))
            @test length(t.tables) == length(full.tables) - 1
            @test Tables.rowcount(t.tables[1]) == Tables.rowcount(full.tables[2])
            @test nrow(DataFrame(t)) == nrow(DataFrame(full)) - Tables.rowcount(full.tables[1])
            close(t)
            close(full)
            @test_throws "No tracks found" SL.table(g; tracks = ["gt1l"])
        end
    end

    @testset "resolve_variable" begin
        g = SL.granule(ATL08_fn)
        t = SL.table(g)
        # non-first partition carries its own track (template-reuse path)
        p = t.tables[end]
        src = getfield(p, :f)
        v = resolve_variable(src, :longitude)
        @test startswith(v.path, src.track * "/")
        @test endswith(v.path, "longitude")
        @test resolve_variable(src, :no_such_column) === nothing
    end

    @testset "SliceRow disables template reuse" begin
        g = SL.granule(ATL03_fn)
        vars = [Variable(:confidence, "heights/signal_conf_ph", Int8, SliceRow(1))]
        t = SL.table(g; tracks = ["gt1l", "gt1r"], variables = vars)

        @test length(t.tables) == 2
        for part in t.tables
            @test DataAPI.nrow(part) == length(Tables.getcolumn(part, :confidence))
        end

        close(t)
    end

    @testset "auto-pull on under-selection" begin
        g = SL.granule(GLAH14_fn)
        dv = SL.default_variables(g)
        minimal = filter(v -> v.name === :height, dv)
        t = SL.table(g; variables = minimal)
        @test Tables.columnnames(t) == [:height]

        # transform auto-pulls lon/lat and keeps them in the result
        r = map(ToEGM2008(), t)
        @test Set(Tables.columnnames(r)) == Set([:height, :longitude, :latitude])
        @test sum(skipmissing(r.height)) != sum(skipmissing(collect(t).height))

        # filter auto-pulls lon/lat, keeps them, and removes rows
        ext = Extent(X = (-180.0, 0.0), Y = (-90.0, 90.0))
        f = filter(InExtent(ext), t)
        @test Set(Tables.columnnames(f)) == Set([:height, :longitude, :latitude])
        @test length(f.height) < DataAPI.nrow(t)
    end

    @testset "lazy operation pipeline" begin

        g = SL.granule(GLAH14_fn)
        minimal = filter(v -> v.name === :height, SL.default_variables(g))
        t = SL.table(g; variables = minimal)
        ext = Extent(X = (170.0, 180.0), Y = (-90.0, -85))

        # Eager chaining materializes after the first op and cannot auto-pull later inputs.
        @test_throws ArgumentError filter(ICESat.Quality(), map(ICESat.SaturationCorrect(), t))

        df = (t |>
              ICESat.SaturationCorrect() |>
              InExtent(ext) |>
              ICESat.Quality() |>
              DataFrame)
        @test nrow(df) == 478
        @test df.height[1] == 2257.6730000000002
        @test metadata(df, "id") == SL.id(g)
        # SaturationCorrect adds a sentence to the description of the height it changes
        description = colmetadata(t, :height, "description")
        @test startswith(colmetadata(df, :height, "description"), description * " ")
        @test occursin("SaturationCorrect()", colmetadata(df, :height, "description"))
        nodescription(meta) = filter(kv -> first(kv) != "description", meta)
        @test nodescription(colmetadata(df, :height)) == nodescription(colmetadata(t, :height))
        @test colmetadata(df, :saturation_correction, "units") == "meters"
        @test !haskey(colmetadata(df, :saturation_correction), "DIMENSION_LIST")
        @test !haskey(colmetadata(df, :saturation_correction), "REFERENCE_LIST")
        @test Set(names(df)) == Set(string.([
            :height, :saturation_correction, :longitude, :latitude,
            :elev_use_flg, :attitude, :i_numPk,
        ]))

        # Each transform updates the metadata of the columns that it changes
        full = SL.table(g)
        p = full |> ICESat.SaturationCorrect() |> ICESat.TopexToWGS84() |> ToLongitude180() |> ToEGM2008()
        height = colmetadata(p, :height, "description")
        @test startswith(height, colmetadata(full, :height, "description"))
        @test all(op -> occursin(op, height), ("SaturationCorrect()", "TopexToWGS84()", "ToEGM2008()"))
        @test occursin("TopexToWGS84()", colmetadata(p, :height_reference, "description"))
        @test colmetadata(full, :height, "standard_name") == "height_above_reference_ellipsoid"
        @test colmetadata(p, :height, "standard_name") == "height_above_geoid"
        @test occursin("ToLongitude180()", colmetadata(p, :longitude, "description"))
        @test colmetadata(full, :longitude, "valid_max") == [360.0]
        @test (colmetadata(p, :longitude, "valid_min"), colmetadata(p, :longitude, "valid_max")) == (-180.0, 180.0)
        @test colmetadata(p, :latitude) == colmetadata(full, :latitude)
        # A column by its position, as for the table
        q = full |> ICESat.Quality()
        @test colmetadata(q, 1) == colmetadata(full, 1)
        @test colmetadata(q, 1, "units") == colmetadata(full, 1, "units")
        # A change to the returned metadata does not change the metadata of the pipe
        colmetadata(q, :longitude)["valid_max"][1] = 0.0
        colmetadata(q, :longitude, "valid_max")[1] = 0.0
        @test colmetadata(q, :longitude, "valid_max") == [360.0]
        close(full)

        close(t)
    end

    @testset "mission operation modules" begin
        @test Set((:Quality, :SaturationCorrect, :TopexToWGS84)) ⊆ Set(names(ICESat))
        @test Set((:Quality, :Classify)) ⊆ Set(names(ICESat2))
        @test Set((:Quality, :Sensitivity)) ⊆ Set(names(GEDI))
    end

    @testset "product-aware ICESat.Quality" begin
        g14 = SL.granule(GLAH14_fn)
        # the attitude column is selected by granule dispatch in `inputs`
        @test any(v -> v.name === :attitude, SL._inputs(ICESat.Quality(), g14))
        g6 = SL.granule(GLAH06_fn)
        @test any(v -> v.name === :sigma_att_flg, SL._inputs(ICESat.Quality(), g6))

        t = SL.table(g14)
        f = filter(ICESat.Quality(), t)
        @test f isa SL.Table
        @test length(f.height) < DataAPI.nrow(t)
        # mask agrees with the legacy function
        @test count(SL.icesat_quality(t)) == length(f.height)
    end

    @testset "ICESat2.Quality" begin
        for filename in (ATL03_fn, ATL06_fn, ATL08_fn)
            g = SL.granule(filename)
            t = SL.table(g; tracks = ["gt1l"])
            quality = Tables.getcolumn(t, :quality)
            expected = count(quality) do value
                !ismissing(value) && (
                    value isa Bool ? value :
                    value isa Number ? iszero(value) : value == "nominal"
                )
            end
            f = filter(ICESat2.Quality(), t)
            @test length(f.height) == expected
            close(t)
        end

        t12 = SL.table(SL.granule(ATL12_fn); tracks = ["gt1l"])
        @test_throws ArgumentError filter(ICESat2.Quality(), t12)
        close(t12)
    end

    @testset "ICESat2.Classify" begin
        g = SL.granule(ATL03_fn)
        g8 = SL.granule(ATL08_fn)
        t = SL.table(g; tracks = ["gt3l"])
        pipeline = t |> ICESat2.Classify(g8)
        df = DataFrame(pipeline)

        # All photons stay, with only the classification column added, with the class
        # names of the ATL08 file
        @test nrow(df) == nrow(DataFrame(t))
        @test setdiff(propertynames(df), propertynames(DataFrame(t))) == [:classification]
        @test levels(df.classification) == ["noise", "ground", "canopy", "top_of_canopy"]
        # with the metadata of the ATL08 classes
        @test colmetadata(df, :classification, "flag_meanings") == "noise ground canopy top_of_canopy"
        @test colmetadata(df, :classification, "long_name") == "photon land atbd classification"
        @test colmetadata(df, :height) == colmetadata(t, :height)
        classification_col = findfirst(==(:classification), propertynames(df))
        @test colmetadata(pipeline, classification_col) == colmetadata(df, :classification)
        @test colmetadata(pipeline, classification_col, "flag_meanings") == "noise ground canopy top_of_canopy"

        # The same classes as `classify`, which uses other names
        renamed = Dict(
            "noise" => "noise",
            "ground" => "ground",
            "low_canopy" => "canopy",
            "high_canopy" => "top_of_canopy",
            "unclassified" => missing,
        )
        old = only(SL.classify(g, g8; tracks = ("gt3l",)))
        @test isequal(unwrap.(df.classification), [renamed[c] for c in old.classification])

        # Each class is at its photon, which ATL03 `ph_index_beg` (the row of the first
        # photon of each segment) also gives, independent of the order of the photons
        first_row = h5open(ATL03_fn) do file
            Dict(zip(read(file, "gt3l/geolocation/segment_id"), read(file, "gt3l/geolocation/ph_index_beg")))
        end
        segment, index, flag = h5open(ATL08_fn) do file
            map(name -> read(file, "gt3l/signal_photons/$name"), ("ph_segment_id", "classed_pc_indx", "classed_pc_flag"))
        end
        rows = [first_row[s] + i - 1 for (s, i) in zip(segment, index)]
        @test levelcode.(df.classification[rows]) == flag .+ 1
        @test count(!ismissing, df.classification) == length(rows)

        # Without an ATL08 granule, `convert` finds it
        @test isequal(DataFrame(t |> ICESat2.Classify()), df)

        # The join comes first in the pipe, so a filter after it keeps the class of
        # each photon that stays, and a filter before it is an error
        after = t |> ICESat2.Classify(g8) |> ICESat2.Quality() |> DataFrame
        @test nrow(after) == nrow(t |> ICESat2.Quality() |> DataFrame) < nrow(df)
        @test_throws ArgumentError t |> ICESat2.Quality() |> ICESat2.Classify(g8)

        # The tracks combine in one DataFrame
        two = SL.table(g; tracks = ["gt1l", "gt3l"])
        both = two |> ICESat2.Classify(g8) |> DataFrame
        @test nrow(both) == nrow(DataFrame(two))
        @test isequal(unwrap.(both.classification[(end - nrow(df) + 1):end]), unwrap.(df.classification))
        close(two)

        # A join needs the tracks of a table from `table(g)`, and an ATL03 granule
        @test_throws ArgumentError collect(t) |> ICESat2.Classify(g8)
        t8 = SL.table(g8; tracks = ["gt3l"])
        @test_throws ArgumentError t8 |> ICESat2.Classify(g8) |> DataFrame
        close(t8)
        close(t)
    end

    @testset "GEDI.Quality" begin
        g = SL.granule(GEDI02_fn)
        track = ["BEAM0000"]
        t = SL.table(g; tracks = track)
        filtered = filter(GEDI.Quality(), t)
        legacy = SL.points(g; tracks = track, filtered = true)
        @test length(filtered.height) == length(legacy.height)

        sensitive = filter(GEDI.Sensitivity(), filtered)
        @test length(sensitive.height) <= length(filtered.height)
        @test all(x -> 0.9 < x <= 1, sensitive.sensitivity)

        stricter = collect(t |> GEDI.Quality() |> GEDI.Sensitivity(gt = 0.95))
        @test all(x -> 0.95 < x <= 1, stricter.sensitivity)

        @test_throws ArgumentError GEDI.Sensitivity(-0.1)
        @test_throws ArgumentError GEDI.Sensitivity(gt = 1.0)
        close(t)
    end

    @testset "GEDI L2A version 3" begin
        g = SL.granule(GEDI02v3_fn)
        tracks = ["BEAM0000", "BEAM0101"]
        t = SL.table(g; tracks = tracks)
        df = DataFrame(t)
        @test nrow(df) == 1198 + 1206

        # `quality` is the version 3 flag, l2a_quality_flag_rel3
        raw = h5open(GEDI02v3_fn) do f
            vcat((read(f["$b/l2a_quality_flag_rel3"]) for b in tracks)...)
        end
        @test df.quality == (raw .!= 0)

        # Quality reads l2_algrunflag instead of selected_algorithm (whose
        # valid_range is 1-6 in version 3 although group 10 is used)
        names = [v.name for v in SL._inputs(GEDI.Quality(), g)]
        @test :l2_algrun in names
        @test :selected_algorithm ∉ names
        filtered = filter(GEDI.Quality(), t)
        legacy = SL.points(g; tracks = tracks, filtered = true)
        @test length(filtered.height) == length(legacy.height)
        @test 0 < length(filtered.height) < nrow(df)

        stricter = collect(t |> GEDI.Quality() |> GEDI.Sensitivity(gt = 0.95))
        @test all(x -> 0.95 < x <= 1, stricter.sensitivity)

        # canopy schema with the version-specific quality flag
        c = DataFrame(SL.table(g; tracks = tracks, variables = SL.gedi_l2a_canopy_variables(g)))
        @test nrow(c) == nrow(df)
        @test c.quality == df.quality

        # sourceless tables: version 3 columns validate, missing algorithm columns throw
        q = DataFrame(collect(t |> GEDI.Quality()))
        cols = DataFrame(SL.table(g; tracks = tracks, variables = SL._inputs(GEDI.Quality(), g)))
        @test count(SL._mask(GEDI.Quality(), cols)) == nrow(q)
        @test_throws ArgumentError SL._mask(GEDI.Quality(), select(cols, Not(:l2_algrun)))
        close(t)
    end

    @testset "partitioned map" begin
        g = SL.granule(ATL08_fn)
        t = SL.table(g)
        r = map(ToEGM2008(), t)
        @test r isa SL.PartitionedTable
        @test length(r.height) == DataAPI.nrow(t)
    end

    @testset "partitioned metadata" begin
        g = SL.granule(ATL08_fn)
        t = SL.table(g)
        @test t isa SL.H5Tables.PartitionedH5Table
        p1 = t.tables[1]
        # table-level metadata delegates to the first partition / granule
        @test metadata(t, "id") == SL.id(g)
        @test "id" in metadatakeys(t)
        @test "rgt" in metadatakeys(t)
        @test collect(metadatakeys(t)) == collect(metadatakeys(p1))
        # column metadata delegates to the first partition
        @test colmetadatakeys(t) == colmetadatakeys(p1)
        @test colmetadata(t, :latitude) == colmetadata(p1, :latitude)
    end

    @testset "mutating verbs" begin
        g = SL.granule(GLAH14_fn)
        mt = collect(SL.table(g))
        s0 = sum(skipmissing(mt.height))
        map!(ICESat.SaturationCorrect(), mt)
        @test sum(skipmissing(mt.height)) != s0

        n0 = length(mt.height)
        filter!(ICESat.Quality(), mt)
        @test length(mt.height) < n0
    end

    @testset "errors and guard rails" begin
        df = DataFrame(height = [1.0, 2.0, 3.0])
        # transform on a sourceless table missing inputs → instructive error
        @test_throws ArgumentError map(ToEGM2008(), df)
        # wrong verb for the kind of op → no method (filter wants a Filter, map a Transform)
        g = SL.granule(GLAH14_fn)
        @test_throws MethodError filter(ToEGM2008(), SL.table(g))
        @test_throws MethodError map(ICESat.Quality(), SL.table(g))
        # product-bound op on a non-ICESat granule → applicability error
        gedi = SL.granule(GEDI02_fn)
        @test_throws ArgumentError map(ICESat.TopexToWGS84(), SL.table(gedi))
        @test_throws ArgumentError filter(ICESat.Quality(), SL.table(gedi))
    end
end

@testset "explore keys" begin
    fn = joinpath(mktempdir(), "keys.h5")
    h5open(fn, "w") do f
        f["x"] = [1.0, 2.0, 3.0]
    end
    # Move down to the dataset, select it with Space, then press `key`
    terminal(key) = REPL.Terminals.TTYTerminal(
        "xterm", (s = Base.BufferStream(); write(s, "\e[B", " ", key); s), IOBuffer(), IOBuffer())
    nfiles() = HDF5.API.h5f_get_obj_count(HDF5.API.H5F_OBJ_ALL, HDF5.API.H5F_OBJ_FILE)
    H = SpaceAltimetry.H5Tables
    # The test terminal cannot enter raw mode, which TerminalMenus warns about
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
        h5open(fn, "r") do f
            # Enter and q keep the selection
            @test H.select(f; term = terminal("\r")) == (["x"], Pair{Symbol,String}[])
            @test H.select(f; term = terminal("q")) == (["x"], Pair{Symbol,String}[])
            # Ctrl-C cancels
            @test_throws InterruptException H.select(f; term = terminal("\x03"))
            @test isnothing(H._EXPLORER_CTX[])
        end
        # explore closes the file it opened when you cancel
        n = nfiles()
        @test_throws InterruptException explore(fn; term = terminal("\x03"))
        @test nfiles() == n
        t = explore(fn; term = terminal("\r"))
        @test DataFrame(t).x == [1.0, 2.0, 3.0]
        close(t)
        g = SpaceAltimetry.granule(ATL08_fn)
        @test_throws InterruptException SpaceAltimetry.explore(g; term = terminal("\x03"))
        @test nfiles() == n
    end
end
