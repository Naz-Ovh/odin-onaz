package main

import "core:crypto/hash"
import "core:os"
import "core:path/slashpath"
import "core:sort"
import "core:strings"

DIGEST_ALGORITHM :: hash.Algorithm.SHA256
Digest :: [32]u8

// Package is one directory holding .odin files. files also covers test data in
// subfolders that are not packages themselves. All paths are relative to root.
Package :: struct {
	dir:         string,
	has_test:    bool,
	files:       [dynamic]string,
	imports:     [dynamic]string,
	settings:    string, // Extra run settings of this package's own tests.
	content:     Digest, // Hash of files alone.
	fingerprint: Digest, // Hash of content plus everything it imports.
	passed:      Digest, // Fingerprint of the last passing run; zero if none.
}

// Extra_Input names a package whose tests read files of other packages.
Extra_Input :: struct {
	dir:   string,
	reads: []string,
}

@(rodata)
EXTRA_INPUTS := [?]Extra_Input {
	{dir = "tools/native_libs", reads = {"lib/js", "lib/crypto/secp256k1"}},
}

// scan_packages finds every package under root, sorted by directory, and
// hashes its files. Allocations are never freed one by one; pass an arena.
@(require_results)
scan_packages :: proc(root: string, allocator := context.allocator) -> (pkgs: []Package, err: os.Error) {
	files := list_files(root, allocator) or_return
	list := make([dynamic]Package, allocator)
	index := make(map[string]int, allocator)
	for file in files {
		if !strings.has_suffix(file, ".odin") {
			continue
		}
		dir := parent_dir(file)
		if dir not_in index {
			index[dir] = len(list)
			append(&list, Package {
				dir = dir,
				files = make([dynamic]string, allocator),
				imports = make([dynamic]string, allocator),
			})
		}
		if strings.has_suffix(file, "_test.odin") {
			list[index[dir]].has_test = true
		}
	}
	for file in files {
		if owner, found := owning_package(index, file); found {
			append(&list[owner].files, file)
		}
	}
	for &pkg in list {
		hash_package(root, &pkg, allocator) or_return
	}
	sort.quick_sort_proc(list[:], proc(a, b: Package) -> int { return strings.compare(a.dir, b.dir) })
	return list[:], nil
}

// list_files returns every file under root as a sorted, slash-separated
// relative path. It skips the same directories as tools/gate.
@(require_results)
list_files :: proc(root: string, allocator := context.allocator) -> (files: []string, err: os.Error) {
	absolute := os.get_absolute_path(root, allocator) or_return
	list := make([dynamic]string, allocator)
	walker := os.walker_create(absolute)
	defer os.walker_destroy(&walker)
	for info in os.walker_walk(&walker) {
		if _, walk_err := os.walker_error(&walker); walk_err != nil {
			return nil, walk_err
		}
		relative := strings.trim_left(info.fullpath[len(absolute):], "/\\")
		if info.type == .Directory {
			switch info.name {
			case ".git", "node_modules", ".svelte-kit":
				os.walker_skip_dir(&walker)
			case "build":
				if relative == "build" {
					os.walker_skip_dir(&walker)
				}
			}
			continue
		}
		if info.type != .Regular {
			continue
		}
		owned := strings.clone(relative, allocator) or_return
		slashed, _ := strings.replace_all(owned, "\\", "/", allocator)
		append(&list, slashed)
	}
	if _, walk_err := os.walker_error(&walker); walk_err != nil {
		return nil, walk_err
	}
	sort.quick_sort(list[:])
	return list[:], nil
}

parent_dir :: proc(file: string) -> string {
	slash := strings.last_index_byte(file, '/')
	return file[:slash] if slash > 0 else "."
}

// owning_package finds the nearest directory above file that is a package.
owning_package :: proc(index: map[string]int, file: string) -> (owner: int, found: bool) {
	dir := parent_dir(file)
	for {
		if owner, found = index[dir]; found || dir == "." {
			return
		}
		dir = parent_dir(dir)
	}
}

// hash_package fills content from file names and bytes, and collects imports.
@(require_results)
hash_package :: proc(root: string, pkg: ^Package, allocator := context.allocator) -> os.Error {
	for extra in EXTRA_INPUTS {
		if extra.dir == pkg.dir {
			append(&pkg.imports, ..extra.reads)
		}
	}
	ctx: hash.Context
	hash.init(&ctx, DIGEST_ALGORITHM)
	for file in pkg.files {
		path := os.join_path({root, file}, allocator) or_return
		data := os.read_entire_file(path, context.allocator) or_return
		defer delete(data)
		hash_field(&ctx, transmute([]u8)file)
		hash_field(&ctx, data)
		if strings.has_suffix(file, ".odin") {
			collect_imports(pkg, string(data), allocator)
		}
	}
	hash.final(&ctx, pkg.content[:])
	return nil
}

// hash_field hashes a length before the bytes, so fields cannot run together.
hash_field :: proc(ctx: ^hash.Context, data: []u8) {
	size := transmute([8]u8)u64le(len(data))
	hash.update(ctx, size[:])
	hash.update(ctx, data)
}

// collect_imports adds the collection directories a source file imports.
// core:, base: and vendor: are covered by the compiler version instead.
collect_imports :: proc(pkg: ^Package, source: string, allocator := context.allocator) {
	rest := source
	for line in strings.split_lines_iterator(&rest) {
		trimmed := strings.trim_space(line)
		if !strings.has_prefix(trimmed, "import") {
			continue
		}
		open := strings.index_byte(trimmed, '"')
		if open < 0 {
			continue
		}
		path := trimmed[open + 1:]
		end := strings.index_byte(path, '"')
		if end < 0 {
			continue
		}
		path = path[:end]
		dir: string
		if strings.has_prefix(path, "onaz:") {
			dir = slashpath.join({"lib", path[len("onaz:"):]}, allocator)
		} else if !strings.contains(path, ":") {
			dir = slashpath.join({pkg.dir, path}, allocator)
		} else {
			continue
		}
		append(&pkg.imports, dir)
	}
}

// fingerprint_packages combines each package with everything it imports,
// directly or not. toolchain covers the compiler version and test flags.
fingerprint_packages :: proc(pkgs: []Package, toolchain: string, allocator := context.allocator) {
	index := make(map[string]int, allocator)
	for pkg, i in pkgs {
		index[pkg.dir] = i
	}
	reached := make([]bool, len(pkgs), allocator)
	pending := make([dynamic]int, allocator)
	for &pkg, i in pkgs {
		for &r in reached {
			r = false
		}
		reached[i] = true
		append(&pending, i)
		for len(pending) > 0 {
			for dir in pkgs[pop(&pending)].imports {
				if next, found := index[dir]; found && !reached[next] {
					reached[next] = true
					append(&pending, next)
				}
			}
		}
		ctx: hash.Context
		hash.init(&ctx, DIGEST_ALGORITHM)
		hash_field(&ctx, transmute([]u8)toolchain)
		hash_field(&ctx, transmute([]u8)pkg.dir)
		hash_field(&ctx, transmute([]u8)pkg.settings)
		for r, dependency in reached {
			if r {
				hash_field(&ctx, transmute([]u8)pkgs[dependency].dir)
				hash.update(&ctx, pkgs[dependency].content[:])
			}
		}
		hash.final(&ctx, pkg.fingerprint[:])
	}
}
