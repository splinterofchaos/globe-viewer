//! zig build            build the app into zig-out/bin (with its assets beside it)
//! zig build run        build and run it
//! zig build run-live   build it and run a copy from a temporary folder, so that it can be rebuilt as it runs
//! zig build test       run the unit tests
//! zig build bake       regenerate assets/world_*.bin and assets/regions.bin from the Natural Earth data in static_assets/ne
//!                      and the regions' endonyms in static_assets/wikidata
//! zig build cities     regenerate assets/cities.tsv from the Natural Earth data in static_assets/ne (needs Python)
//! zig build package    make zig-out/globe-windows-x64.zip, the app and its assets to give to others
//! zig build heights    regenerate assets/heights.bin from the Terrain Tiles data set (needs Python)
//! zig build height-tiles  make assets/heights_tiles.bin, the height map at twice the size for close views (needs Python)
//! zig build satellite  fetch NASA's Blue Marble and make assets/satellite.bin and assets/satellite_tiles.bin, the satellite view's picture (needs Python)
//! zig build flags      fetch the countries' and regions' flags into assets/flags (needs Python and curl)
//!
//! Nothing in the folder `assets` is kept in version control: it is what
//! those steps make for the app to read, and in `assets/downloads` what
//! they fetch to make it from. The folder can be deleted, and the next
//! build makes again whatever is missing, which takes a while: the height
//! map and the satellite picture are downloaded, over a gigabyte together.
//! What the app ships with as it is (the fonts, the flagpole's model) and
//! what the maps are baked from (Natural Earth, the regions' endonyms) is
//! kept, in `static_assets`.

const std = @import("std");
const sokol = @import("sokol");

/// Levels of detail baked from Natural Earth; see tools/bake.zig.
const map_scales = [_][]const u8{ "50m", "10m" };

/// The release package's name: the zip file's, and the folder's inside it.
const package_name = "globe-windows-x64";

/// What tools/bake_heights.py writes and tools/pack_heights.zig reads.
const heights_png = "assets/downloads/heights.png";
/// The same of tools/bake_satellite.py and tools/pack_satellite.zig.
const satellite_png = "assets/downloads/satellite.png";
/// The app's icon, 256 pixels square.
const icon_png = "static_assets/icon.png";
/// The folders of static_assets that the app reads, among its assets.
const kept_assets = [_][]const u8{ "fonts", "models" };
/// The files of assets that the app reads: all of it but the downloads.
const made_assets = [_][]const u8{ "world_50m.bin", "world_10m.bin", "regions.bin", "cities.tsv", "heights.bin", "heights_tiles.bin", "satellite.bin", "satellite_tiles.bin" };

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    // Optimised by default, since this is an app to use rather than a library to debug.
    const optimize = b.option(std.builtin.OptimizeMode, "optimize", "Debug, ReleaseSafe (default), ReleaseFast or ReleaseSmall") orelse .ReleaseSafe;

    // --- the assets that are made, not kept ----------------------------------

    const bake_step = b.step("bake", "Rebuild assets/world_*.bin and assets/regions.bin from the Natural Earth data in static_assets/ne");
    const cities_step = b.step("cities", "Rebuild assets/cities.tsv from the Natural Earth populated places in static_assets/ne (needs Python)");
    cities_step.dependOn(&python(b, &.{"tools/bake_cities.py"}).step);
    const heights_step = b.step("heights", "Rebuild assets/heights.bin from the Terrain Tiles data set (needs Python with numpy and Pillow)");
    // The script writes a PNG, which is then packed as the app reads it.
    const pack_step = b.step("pack-heights", "Rebuild assets/heights.bin from the PNG that `zig build heights` left in assets/downloads");
    addPacking(b, "heights", heights_png, pack_step, heights_step, python(b, &.{"tools/bake_heights.py"}));
    // The height map at twice the size, as tiles, is extra.
    const height_tiles_step = b.step("height-tiles", "Make assets/heights_tiles.bin, the height map at twice the size for close views, from the Terrain Tiles data set (needs Python with numpy and Pillow)");
    const bake_height_tiles = python(b, &.{ "tools/bake_heights.py", "fine" });
    height_tiles_step.dependOn(&bake_height_tiles.step);
    // The satellite picture is fetched and packed the same way. Without
    // it the app runs, with the political map only.
    const satellite_step = b.step("satellite", "Rebuild assets/satellite.bin from NASA's Blue Marble, fetched from Wikimedia Commons (needs Python with Pillow, and curl)");
    const pack_satellite_step = b.step("pack-satellite", "Rebuild assets/satellite.bin from the PNG that `zig build satellite` left in assets/downloads");
    addPacking(b, "satellite", satellite_png, pack_satellite_step, satellite_step, python(b, &.{"tools/bake_satellite.py"}));
    // Without the flags the app runs, with the system's cursor over land.
    const flags_step = b.step("flags", "Fetch each country's and region's flag into assets/flags from Wikimedia Commons (needs Python and curl)");
    const fetch_flags = python(b, &.{"tools/fetch_flags.py"});
    if (b.args) |args| fetch_flags.addArgs(args);
    flags_step.dependOn(&fetch_flags.step);

    // In a fresh copy of the project these files are missing.
    const maps_missing = !exists(b, "assets/regions.bin") or for (map_scales) |scale| {
        if (!exists(b, b.fmt("assets/world_{s}.bin", .{scale}))) break true;
    } else false;
    const cities_missing = !exists(b, "assets/cities.tsv");

    // --- the app -----------------------------------------------------------

    // The steps above write into these, which a fresh copy does not have.
    for ([_][]const u8{"assets/downloads"}) |folder| try b.build_root.handle.createDirPath(b.graph.io, folder);

    // Direct3D 11 unless asked: sokol's Vulkan backend is a trial.
    const graphics: Graphics = if (b.option(bool, "vulkan", "Draw with Vulkan, not Direct3D 11 (a trial; needs the Vulkan headers, see -Dvulkan-headers)") orelse false)
        .{ .vulkan_headers = b.option([]const u8, "vulkan-headers", "The folder that vulkan/vulkan.h is in (default: third_party/vulkan/include, which is not kept in version control)") orelse
            b.pathFromRoot("third_party/vulkan/include") }
    else
        .direct3d11;

    const exe = try addApp(b, target, optimize, graphics);
    b.installArtifact(exe);
    // The app reads one folder, beside itself: what is made (assets,
    // without the downloads) and what is kept (the fonts and models of
    // static_assets) are put together there. A model's Blender file is its
    // source; the app reads the export.
    const model_sources: []const []const u8 = &.{ ".blend", ".blend1" };
    const install_assets = b.addInstallDirectory(.{
        .source_dir = b.path("assets/flags"),
        .install_dir = .bin,
        .install_subdir = "assets/flags",
    });
    inline for (made_assets) |file| {
        const install_file = b.addInstallFileWithDir(b.path("assets/" ++ file), .bin, "assets/" ++ file);
        // Whatever is missing is made before any of it is copied.
        install_file.step.dependOn(&install_assets.step);
        b.getInstallStep().dependOn(&install_file.step);
    }
    inline for (kept_assets) |folder| {
        b.getInstallStep().dependOn(&b.addInstallDirectory(.{
            .source_dir = b.path("static_assets/" ++ folder),
            .install_dir = .bin,
            .install_subdir = "assets/" ++ folder,
            .exclude_extensions = model_sources,
        }).step);
    }
    if (maps_missing) install_assets.step.dependOn(bake_step);
    if (cities_missing) install_assets.step.dependOn(cities_step);
    // Packing a PNG takes seconds; making the PNG downloads what it is made of.
    if (!exists(b, "assets/heights.bin")) {
        install_assets.step.dependOn(if (exists(b, heights_png)) pack_step else heights_step);
        // Both height maps are made from the same downloaded tiles, so one at a time.
        if (!exists(b, heights_png)) bake_height_tiles.step.dependOn(heights_step);
    }
    if (!exists(b, "assets/heights_tiles.bin")) install_assets.step.dependOn(height_tiles_step);
    if (!exists(b, "assets/satellite_tiles.bin")) {
        install_assets.step.dependOn(satellite_step);
    } else if (!exists(b, "assets/satellite.bin")) {
        install_assets.step.dependOn(if (exists(b, satellite_png)) pack_satellite_step else satellite_step);
    }
    if (!exists(b, "assets/flags")) install_assets.step.dependOn(flags_step);
    b.getInstallStep().dependOn(&install_assets.step);

    // --- the release package ------------------------------------------------

    // The app as it is given to others: compiled for any x86-64 processor
    // (an ordinary build is tuned to the one it was built on), with its
    // assets, and without what is this computer's own (settings.json, the
    // cache folder) or for debugging (globe.pdb). The attribution and
    // licence notices travel inside globe.exe and in assets/fonts.
    const package_step = b.step("package", "Make zig-out/" ++ package_name ++ ".zip, the app and its assets for 64-bit Windows");
    const package_exe = try addApp(b, b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu, .cpu_model = .baseline }), optimize, graphics);
    // Put together afresh each time, so that nothing else gets in.
    const package_files = b.addWriteFiles();
    _ = package_files.addCopyFile(package_exe.getEmittedBin(), package_name ++ "/globe.exe");
    _ = package_files.addCopyDirectory(b.path("assets/flags"), package_name ++ "/assets/flags", .{});
    inline for (made_assets) |file| _ = package_files.addCopyFile(b.path("assets/" ++ file), package_name ++ "/assets/" ++ file);
    inline for (kept_assets) |folder| {
        _ = package_files.addCopyDirectory(b.path("static_assets/" ++ folder), package_name ++ "/assets/" ++ folder, .{ .exclude_extensions = model_sources });
    }
    // The same assets have to be there as for an ordinary build.
    for (install_assets.step.dependencies.items) |needed| package_files.step.dependOn(needed);
    // Windows' own tar (bsdtar) writes zip files; one found on the PATH
    // might be another, which does not.
    const system_root = b.graph.environ_map.get("SystemRoot") orelse "C:\\Windows";
    const zip = b.addSystemCommand(&.{ b.pathJoin(&.{ system_root, "System32", "tar.exe" }), "-a", "-c", "-f" });
    zip.addArg(b.getInstallPath(.prefix, package_name ++ ".zip"));
    zip.addArg("-C");
    zip.addDirectoryArg(package_files.getDirectory());
    zip.addArg(package_name);
    zip.has_side_effects = true;
    package_step.dependOn(&zip.step);

    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.setCwd(b.path("."));
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run the globe").dependOn(&run.step);

    // The same from a copy, so that the build can go on replacing the
    // app's own file while it runs: for `zig build --watch`.
    const run_live = b.addSystemCommand(&.{ "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File" });
    run_live.addFileArg(b.path("tools/run_live.ps1"));
    run_live.addArg(b.getInstallPath(.bin, exe.out_filename));
    if (b.args) |args| run_live.addArgs(args);
    run_live.step.dependOn(b.getInstallStep());
    run_live.setCwd(b.path("."));
    run_live.has_side_effects = true;
    b.step("run-live", "Run a copy of the globe from a temporary folder, which leaves its file free to be rebuilt").dependOn(&run_live.step);

    // The parts with unit tests; none needs a window.
    const test_step = b.step("test", "Run the unit tests");
    for ([_][]const u8{ "src/camera.zig", "src/flight.zig", "src/spin.zig", "src/places.zig", "src/picking.zig", "src/text_field.zig", "src/search_box.zig", "src/ui.zig", "src/settings.zig", "src/skeleton.zig", "src/labels.zig", "src/cities.zig", "src/codepoints.zig", "src/unicode.zig", "src/line_breaks.zig", "src/mipmap.zig", "src/highest_ground.zig", "src/slope_variance.zig", "src/heights_file.zig", "src/bc1.zig", "src/satellite_file.zig", "src/satellite_tiles.zig", "src/lamp.zig", "src/cursor_shape.zig", "src/air.zig", "src/cloth.zig", "src/cursor_model.zig", "src/obj_model.zig", "src/rope.zig", "src/frame_pacing.zig", "src/file_dialog.zig", "src/graticule.zig", "src/hsv.zig", "src/word_wrap.zig", "src/markdown.zig", "src/documents.zig" }) |file| {
        const test_module = b.createModule(.{
            .root_source_file = b.path(file),
            .target = b.graph.host,
            // The flag's tests simulate seconds of cloth and air, which
            // take minutes without optimisation.
            .optimize = if (std.mem.indexOf(u8, file, "air") != null or std.mem.indexOf(u8, file, "cloth") != null or std.mem.indexOf(u8, file, "cursor_model") != null) .ReleaseSafe else .Debug,
        });
        addUtf8proc(b, test_module);
        addDelaunay(b, test_module);
        if (std.mem.eql(u8, file, "src/documents.zig")) addDocuments(b, test_module);
        const tests = b.addTest(.{ .root_module = test_module });
        const run_tests = b.addRunArtifact(tests);
        // places.zig is tested on a baked map file.
        if (maps_missing) run_tests.step.dependOn(bake_step);
        test_step.dependOn(&run_tests.step);
    }

    // Shaping is tested on real names with the app's own fonts, so these
    // tests need the C libraries and are run from the project's folder.
    const shaping_module = b.createModule(.{
        .root_source_file = b.path("src/shaping.zig"),
        .target = b.graph.host,
        .link_libc = true,
    });
    addStb(b, shaping_module);
    addHarfBuzz(b, shaping_module);
    addUtf8proc(b, shaping_module);
    const run_shaping_tests = b.addRunArtifact(b.addTest(.{ .root_module = shaping_module }));
    run_shaping_tests.setCwd(b.path("."));
    test_step.dependOn(&run_shaping_tests.step);

    // --- the map baker -----------------------------------------------------

    const bake_module = b.createModule(.{
        .root_source_file = b.path("tools/bake.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseFast,
        .link_libcpp = true,
        .imports = &.{
            .{ .name = "worldfile", .module = b.createModule(.{ .root_source_file = b.path("src/worldfile.zig") }) },
            // The app's uppercase mapping, for the capitals the baker
            // writes ready made (tools/region_endonyms.zig).
            .{ .name = "codepoints", .module = b.createModule(.{ .root_source_file = b.path("src/codepoints.zig") }) },
        },
    });
    addUtf8proc(b, bake_module);
    bake_module.addIncludePath(b.path("third_party"));
    bake_module.addCSourceFile(.{ .file = b.path("tools/triangulate.cpp"), .flags = &.{"-std=c++17"} });
    const bake_exe = b.addExecutable(.{ .name = "bake", .root_module = bake_module });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = bake_module })).step);

    for (map_scales) |scale| {
        const bake = b.addRunArtifact(bake_exe);
        bake.setCwd(b.path("."));
        bake.addArgs(&.{ scale, "static_assets/ne", b.fmt("assets/world_{s}.bin", .{scale}) });
        if (b.args) |args| bake.addArgs(args);
        bake.has_side_effects = true;
        bake_step.dependOn(&bake.step);
    }
    const bake_regions = b.addRunArtifact(bake_exe);
    bake_regions.setCwd(b.path("."));
    bake_regions.addArgs(&.{ "regions", "static_assets/ne", "assets/regions.bin", "static_assets/wikidata/region_endonyms.tsv" });
    bake_regions.has_side_effects = true;
    bake_step.dependOn(&bake_regions.step);
}

/// What the app draws with.
const Graphics = union(enum) {
    direct3d11,
    /// The folder that vulkan/vulkan.h is in.
    vulkan_headers: []const u8,
};

/// The app, compiled for a target.
fn addApp(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, graphics: Graphics) !*std.Build.Step.Compile {
    const vulkan = graphics == .vulkan_headers;
    const sokol_dep = b.dependency("sokol", .{ .target = target, .optimize = optimize, .vulkan = vulkan });
    const sokol_module = sokol_dep.module("sokol");

    // src/shaders.glsl is compiled for Direct3D 11 (or to SPIR-V, for
    // Vulkan) and exposed to the app as the "shaders" module.
    const shaders_module = try sokol.shdc.createModule(b, "shaders", sokol_module, .{
        .shdc_dep = sokol_dep.builder.dependency("shdc", .{}),
        .input = "src/shaders.glsl",
        .output = "shaders.zig",
        .slang = .{ .hlsl5 = !vulkan, .spirv_vk = vulkan },
        // Direct3D gets its shaders compiled here, not each time the app starts.
        .bytecode = true,
    });

    const app_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "sokol", .module = sokol_module },
            .{ .name = "shaders", .module = shaders_module },
        },
    });
    switch (graphics) {
        .direct3d11 => {},
        .vulkan_headers => |headers| {
            sokol_dep.artifact("sokol_clib").root_module.addSystemIncludePath(.{ .cwd_relative = headers });
            // The loader, vulkan-1.dll, comes with the graphics driver; its
            // import library is made here from the list of its functions.
            const dlltool = b.addSystemCommand(&.{ b.graph.zig_exe, "dlltool", "-m", "i386:x86-64", "-d" });
            dlltool.addFileArg(b.path("third_party/vulkan/vulkan-1.def"));
            dlltool.addArg("-l");
            app_module.addObjectFile(dlltool.addOutputFileArg("libvulkan-1.a"));
        },
    }
    addStb(b, app_module);
    // The icon: the window's is decoded from the picture as the app starts
    // (src/app_icon.zig); the one Windows shows for the program's file is
    // linked into it, as an icon file that holds the same PNG.
    app_module.addAnonymousImport("icon_png", .{ .root_source_file = b.path(icon_png) });
    if (target.result.os.tag == .windows) {
        const png = @embedFile(icon_png);
        var size: [4]u8 = undefined;
        std.mem.writeInt(u32, &size, png.len, .little);
        // One picture; a width and height of 0 stand for 256; 32 bits to a
        // pixel; the picture's bytes follow these 22.
        const head = [_]u8{ 0, 0, 1, 0, 1, 0 } ++ [_]u8{ 0, 0, 0, 0, 1, 0, 32, 0 } ++ size ++ [_]u8{ 22, 0, 0, 0 };
        const resources = b.addWriteFiles();
        _ = resources.add("icon.ico", head ++ png);
        app_module.addWin32ResourceFile(.{ .file = resources.add("icon.rc", "1 ICON \"icon.ico\"\n") });
    }
    if (target.result.os.tag == .windows) app_module.addCSourceFile(.{ .file = b.path("src/d3d11_texture.c"), .flags = &.{"-O2"} });
    addHarfBuzz(b, app_module);
    addUtf8proc(b, app_module);
    addDelaunay(b, app_module);
    addDocuments(b, app_module);

    const exe = b.addExecutable(.{ .name = "globe", .root_module = app_module });
    // Optimised builds are plain windowed apps; debug builds keep a console for log output.
    if (optimize != .Debug) exe.subsystem = .Windows;
    return exe;
}

/// A script of tools/, run by Python from the project's folder.
fn python(b: *std.Build, args: []const []const u8) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{"python"});
    run.addArgs(args);
    run.setCwd(b.path("."));
    run.has_side_effects = true;
    return run;
}

/// Packs the PNG `png` into assets/<name>.bin with tools/pack_<name>.zig,
/// which writes the file as src/<name>_file.zig lays it out. `pack_step`
/// does only that; `whole_step` runs `bake`, which makes the PNG, first.
fn addPacking(b: *std.Build, comptime name: []const u8, png: []const u8, pack_step: *std.Build.Step, whole_step: *std.Build.Step, bake: *std.Build.Step.Run) void {
    const module = b.createModule(.{
        .root_source_file = b.path("tools/pack_" ++ name ++ ".zig"),
        .target = b.graph.host,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .imports = &.{
            .{ .name = name ++ "_file", .module = b.createModule(.{ .root_source_file = b.path("src/" ++ name ++ "_file.zig") }) },
            .{ .name = "stb", .module = b.createModule(.{ .root_source_file = b.path("src/stb.zig") }) },
        },
    });
    addStb(b, module);
    const exe = b.addExecutable(.{ .name = "pack_" ++ name, .root_module = module });
    for ([_]*std.Build.Step{ pack_step, whole_step }) |step| {
        const pack = b.addRunArtifact(exe);
        pack.setCwd(b.path("."));
        pack.addArgs(&.{ png, "assets/" ++ name ++ ".bin" });
        pack.has_side_effects = true;
        if (step == whole_step) pack.step.dependOn(&bake.step);
        step.dependOn(&pack.step);
    }
}

/// Compiles stb_image and stb_truetype (src/stb.c) into a module.
fn addStb(b: *std.Build, module: *std.Build.Module) void {
    module.addIncludePath(b.path("third_party"));
    module.addCSourceFile(.{ .file = b.path("src/stb.c"), .flags = &.{"-O2"} });
}

/// Whether a file of the project is there.
fn exists(b: *std.Build, path: []const u8) bool {
    b.build_root.handle.access(b.graph.io, path, .{}) catch return false;
    return true;
}

/// Makes SOURCES.md and the licence texts available to `@embedFile` in
/// src/documents.zig, which lists the same names.
fn addDocuments(b: *std.Build, module: *std.Build.Module) void {
    for ([_][2][]const u8{
        .{ "SOURCES.md", "SOURCES.md" },
        .{ "licence_harfbuzz", "third_party/harfbuzz/COPYING" },
        .{ "licence_zig", "licences/zig.txt" },
        .{ "licence_mingw_w64", "licences/mingw-w64.txt" },
        .{ "licence_sokol", "licences/sokol.txt" },
        .{ "licence_sokol_zig", "licences/sokol-zig.txt" },
        .{ "licence_stb", "licences/stb.txt" },
        .{ "licence_utf8proc", "licences/utf8proc.md" },
        .{ "licence_cdt", "third_party/CDT/LICENSE" },
        .{ "licence_cdt_predicates", "licences/cdt-predicates.txt" },
        .{ "licence_fonts", "static_assets/fonts/OFL.txt" },
    }) |document| {
        module.addAnonymousImport(document[0], .{ .root_source_file = b.path(document[1]) });
    }
}

/// Compiles utf8proc, the Unicode property tables (see src/unicode.zig),
/// into a module. utf8proc.c includes its data file.
fn addUtf8proc(b: *std.Build, module: *std.Build.Module) void {
    const utf8proc = b.dependency("utf8proc", .{});
    module.link_libc = true;
    module.addCSourceFile(.{
        .file = utf8proc.path("utf8proc.c"),
        // Without this the functions are declared `dllimport` on Windows.
        .flags = &.{ "-O2", "-DUTF8PROC_STATIC" },
    });
}

/// Compiles CDT's Delaunay triangulation (see src/skeleton.zig) into a
/// module, through the C entry point in src/delaunay.cpp. CDT is headers
/// only (third_party/CDT).
fn addDelaunay(b: *std.Build, module: *std.Build.Module) void {
    module.link_libcpp = true;
    module.addIncludePath(b.path("third_party"));
    module.addCSourceFile(.{ .file = b.path("src/delaunay.cpp"), .flags = &.{ "-std=c++17", "-O2" } });
}

/// Compiles HarfBuzz, the text shaper (see src/shaping.zig), into a module.
/// The whole library is one file that includes all the others.
fn addHarfBuzz(b: *std.Build, module: *std.Build.Module) void {
    module.link_libcpp = true;
    module.addCSourceFile(.{
        .file = b.path("third_party/harfbuzz/src/harfbuzz.cc"),
        .flags = &.{
            "-std=c++17",
            "-O2",
            // HarfBuzz is written to do without these parts of C++...
            "-fno-exceptions",
            "-fno-rtti",
            "-fno-threadsafe-statics",
            // ...and the app only shapes text from one thread.
            "-DHB_NO_MT",
            // Zig's checks for undefined behaviour in C are for the app's
            // own code, not for a library this size.
            "-fno-sanitize=undefined",
        },
    });
}
