package main

// Gate runner for the onaz collection (just check / just test /
// just check-cross). Discovers every package directory under the
// collection root (any directory holding .odin files; "test" runs
// only where a *_test.odin file exists) and runs odin check/test
// per package, programs without -no-entry-point, libraries with
// it. Written in Odin (core:os only) so the justfile recipes are
// identical on Linux, macOS and Windows (pwsh): no shell syntax
// beyond invoking this tool. Set ONAZ_SKIP_COMPOSITOR_SMOKE=1 to
// run the platform tests with WAYLAND_DISPLAY removed from the
// child environment, so the live-compositor smoke tests skip
// cleanly on a machine without a focused desktop (see the
// collection README).

import "core:fmt"
import tool_format "core:odin/tool-format"
import "core:os"
import "core:path/filepath"
import "core:sort"
import "core:strings"
import cache_limit "../cache_limit"

VET :: "-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"
SKIP_ENV :: "ONAZ_SKIP_COMPOSITOR_SMOKE"
SKIP_PKG :: "lib/platform"
WASM_TARGET :: "js_wasm32"

// Pure, WASM-safe packages checked with -target:js_wasm32 and no test
// files. net/jsonrpc splits its socket transports into transport_http.odin,
// ws_socket.odin (#+build !js, importing net/http and net/ws) with JS
// stubs (transport_http_js.odin, ws_socket_js.odin) that keep the native
// API shape; mock, custom and WS frame-source transports are portable
// and fully functional on JS. That unblocks chain/evm/rpc, chain/evm/client,
// chain/evm/siwe and chain/evm/ens (ENS resolve and SIWE eip1271/erc6492
// included) without disabling anything.
// File-based APIs in crypto/vault (save_file/load_file) and chain/wallet
// (wallet_save/wallet_load) live in *_file.odin files with #+build !js;
// chain/evm/signer only reached core:os through crypto/vault.
// crypto/secp256k1 builds for js_wasm32 (ffi_js.odin +
// lib/libonaz_secp256k1.wasm.o).
WASM_PKGS :: [?]string{
	"chain/evm/types",
	"chain/evm/abi",
	"chain/evm/eip712",
	"chain/evm/tx",
	"chain/evm/frame_tx",
	"chain/evm/signer",
	"chain/evm/rpc",
	// JS host adapters and the js_wasm32 sample (path relative to lib/).
	"chain/evm/rpc/browser",
	"../examples/evm_browser",
	"chain/evm/client",
	"chain/evm/siwe",
	"chain/evm/ens",
	"chain/evm/eip5792",
	"chain/evm/wallet_calls",
	"chain/evm/indexer",
	"net/jsonrpc",
	"encoding/rlp",
	"encoding/base58",
	"encoding/bcs",
	"encoding/protobuf",
	"encoding/yaml",
	"encoding/toml",
	"encoding/dotenv",
	"encoding/njson",
	"encoding/codec",
	"valo",
	"net/http/multipart",
	"clio",
	"cron",
	"ratelimit",
	"crypto/jwt",
	"crypto/keccak256",
	"crypto/blake3",
	"crypto/totp",
	"crypto/webauthn",
	"nimage/ico",
	"nimage/webp",
	"crypto/bip39",
	"crypto/ripemd160",
	"crypto/slip10",
	"text/unicode_norm",
	"text/markdown",
	"text/glob",
	"chain/solana/core",
	"chain/sui/core",
	"crypto/secp256k1",
	"crypto/bip32",
	"crypto/vault",
	"chain/hedera/core",
	"chain/wallet",
	"chain/wallet/browser",
	"../examples/wallet_browser",
	"../examples/wallet_browser/recovery",
	"id/nuuid",
	"id/ulid",
	"id/nanoid",
}

Pkg :: struct {
	dir:        string,
	is_main:    bool,
	has_test:   bool,
	test_files: [dynamic]string,
}

main :: proc() {
	mode := "check"
	root := "."
	if len(os.args) > 1 {
		mode = os.args[1]
	}
	if len(os.args) > 2 {
		root = os.args[2]
	}
	pkgs, ok := discover(root, context.allocator)
	if !ok {
		fmt.eprintf("gate: discovery failed under %s\n", root)
		os.exit(1)
	}
	defer {
		for pkg in pkgs {
			for test_file in pkg.test_files {
				delete(test_file, context.allocator)
			}
			delete(pkg.test_files)
			delete(pkg.dir, context.allocator)
		}
		delete(pkgs, context.allocator)
	}
	switch mode {
	case "list":
		for p in pkgs {
			fmt.printf("%s main=%v test=%v\n", p.dir, p.is_main, p.has_test)
		}
		fmt.printf("gate: %d packages\n", len(pkgs))
	case "check", "test":
		code := run_gate(root, pkgs, mode == "test", {}, context.allocator)
		os.exit(code)
	case "check-cross":
		code := run_gate(root, pkgs, false, {"windows_amd64", "darwin_arm64"}, context.allocator)
		os.exit(code)
	case "check-wasm":
		code := run_wasm(root, pkgs, context.allocator)
		os.exit(code)
	case:
		fmt.eprintf("gate: unknown mode %s (check|test|check-cross|check-wasm|list)\n", mode)
		os.exit(2)
	}
}

// discover walks root and returns every directory containing at
// least one .odin file, sorted by directory. The top-level build/
// scratch dir and .git are skipped. A directory is a program when
// a non-test file declares "package main".
discover :: proc(root: string, allocator := context.allocator) -> ([]Pkg, bool) {
	pkgs: [dynamic]Pkg
	pkgs.allocator = allocator
	abs_root := absolute_root(root)
	w := os.walker_create(abs_root)
	defer os.walker_destroy(&w)
	for info in os.walker_walk(&w) {
		if path, err := os.walker_error(&w); err != nil {
			fmt.eprintf("gate: walk %s: %s\n", path, err)
			delete(pkgs)
			return nil, false
		}
		if info.type == .Directory {
			if is_skipped_dir(abs_root, info.fullpath) {
				os.walker_skip_dir(&w)
			}
			continue
		}
		if !strings.has_suffix(info.name, ".odin") {
			continue
		}
		dir := dir_of(abs_root, info.fullpath)
		idx := pkg_index(pkgs[:], dir)
		if idx < 0 {
			owned, cerr := strings.clone(dir, allocator)
			if cerr != nil {
				delete(pkgs)
				return nil, false
			}
			append(&pkgs, Pkg{dir = owned})
			idx = len(pkgs) - 1
		}
		if strings.has_suffix(info.name, "_test.odin") {
			pkgs[idx].has_test = true
			test_path, clone_err := strings.clone(info.fullpath, allocator)
			if clone_err != nil {
				delete(pkgs)
				return nil, false
			}
			append(&pkgs[idx].test_files, test_path)
		} else if package_is_main(info.fullpath) {
			pkgs[idx].is_main = true
		}
	}
	sort.quick_sort_proc(pkgs[:], proc(a, b: Pkg) -> int { return strings.compare(a.dir, b.dir) })
	return pkgs[:], true
}

is_skipped_dir :: proc(abs_root: string, fullpath: string) -> bool {
	name := fullpath
	parent := ""
	for i := len(fullpath) - 1; i >= 0; i -= 1 {
		if fullpath[i] == '/' || fullpath[i] == '\\' {
			name = fullpath[i + 1:]
			parent = fullpath[:i]
			break
		}
	}
	if name == ".git" || name == "node_modules" || name == ".svelte-kit" {
		return true
	}
	return name == "build" && parent == abs_root
}

// absolute_root resolves root against the current directory for
// stripping walked (absolute) paths back to package directories.
absolute_root :: proc(root: string) -> string {
	if strings.has_prefix(root, "/") || strings.contains(root, "\\") {
		return root
	}
	cwd, err := os.get_working_directory(context.temp_allocator)
	if err != nil || len(cwd) == 0 {
		return root
	}
	if root == "." || root == "./" {
		return cwd
	}
	trimmed := strings.trim_left(root, "./")
	return fmt.tprintf("%s/%s", cwd, trimmed)
}

// dir_of normalizes a walked file path to its package directory
// relative to root ("log", "gfx/canvas"); files at the root give
// ".".
dir_of :: proc(root: string, fullpath: string) -> string {
	rel := fullpath
	if strings.has_prefix(rel, root) {
		rel = rel[len(root):]
	}
	rel = strings.trim_left(rel, "/\\")
	end := len(rel)
	for i := len(rel) - 1; i >= 0; i -= 1 {
		if rel[i] == '/' || rel[i] == '\\' {
			end = i
			break
		}
	}
	if end == 0 || end == len(rel) {
		if end == 0 && len(rel) > 0 {
			return "."
		}
		return "."
	}
	return rel[:end]
}

pkg_index :: proc(pkgs: []Pkg, dir: string) -> int {
	for p, i in pkgs {
		if p.dir == dir {
			return i
		}
	}
	return -1
}

// package_is_main scans a source file for its package clause.
package_is_main :: proc(path: string) -> bool {
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil {
		return false
	}
	text := string(data)
	for len(text) > 0 {
		nl := strings.index_byte(text, '\n')
		line := text
		if nl >= 0 {
			line = text[:nl]
			text = text[nl + 1:]
		} else {
			text = ""
		}
		line = strings.trim_space(line)
		if strings.has_prefix(line, "package ") {
			return strings.trim_space(line[len("package "):]) == "main"
		}
	}
	return false
}

skip_compositor_requested :: proc() -> bool {
	value, found := os.lookup_env(SKIP_ENV, context.temp_allocator)
	if !found {
		return false
	}
	return len(value) > 0 && value != "0" && value != "false"
}

// child_env returns nil (inherit) normally. When the compositor
// smoke is being skipped for the platform package, it returns the
// current environment without WAYLAND_DISPLAY, allocated in the
// temp arena (freed by the caller per package).
child_env :: proc(pkg: Pkg, skip_smoke: bool) -> []string {
	if !skip_smoke || pkg.dir != SKIP_PKG {
		return nil
	}
	all, err := os.environ(context.temp_allocator)
	if err != nil {
		return nil
	}
	out: [dynamic]string
	out.allocator = context.temp_allocator
	for entry in all {
		if !strings.has_prefix(entry, "WAYLAND_DISPLAY=") {
			append(&out, entry)
		}
	}
	return out[:]
}

// run_wasm checks the named WASM-safe packages for js_wasm32. Odin has
// no flag to skip *_test.odin files, so every discovered test file is
// deleted through the compiler's -overlay JSON (no shell, no copy tree).
// Tests import core:testing -> core:os, which panics on js/wasm.
collection_root :: proc(root: string) -> string {
	if root == "." || root == "./" {
		return "lib"
	}
	trimmed := strings.trim_right(root, "/\\")
	p, err := filepath.join({trimmed, "lib"}, context.temp_allocator)
	if err != nil {
		return "lib"
	}
	return p
}

run_wasm :: proc(root: string, pkgs: []Pkg, allocator := context.allocator) -> int {
	overlay_path, ok := write_test_overlay(pkgs, allocator)
	if !ok {
		return 1
	}
	defer {
		if rerr := os.remove(overlay_path); rerr != nil {
			fmt.eprintf("gate: remove overlay %s: %s\n", overlay_path, rerr)
		}
		delete(overlay_path, allocator)
	}
	col_root := collection_root(root)
	failures := 0
	for pkg_dir in WASM_PKGS {
		pkg_path, join_err := filepath.join({col_root, pkg_dir}, context.temp_allocator)
		if join_err != nil {
			fmt.eprintf("gate: join path %s: %v\n", pkg_dir, join_err)
			failures += 1
			continue
		}
		fmt.printf("gate: check-wasm %s [%s]\n", pkg_dir, WASM_TARGET)
		args := wasm_args(root, pkg_path, overlay_path, allocator)
		code := run_command(args, nil)
		free_all(context.temp_allocator)
		if code != 0 {
			failures += 1
			fmt.eprintf("gate: FAIL %s [%s] (exit %d)\n", pkg_dir, WASM_TARGET, code)
		}
	}
	if failures > 0 {
		fmt.printf("gate: %d of %d wasm commands failed\n", failures, len(WASM_PKGS))
		return 1
	}
	fmt.printf("gate: all %d wasm commands passed\n", len(WASM_PKGS))
	return 0
}

// write_test_overlay writes a Go/Odin -overlay JSON deleting every
// *_test.odin file found anywhere in the collection (including test files
// of packages imported transitively). The returned path is owned by
// allocator and must be removed by the caller.
write_test_overlay :: proc(pkgs: []Pkg, allocator := context.allocator) -> (path: string, ok: bool) {
	overlay := tool_format.Overlay{replace = make(map[string]string)}
	defer delete(overlay.replace)
	for pkg in pkgs {
		for test_file in pkg.test_files {
			overlay.replace[test_file] = ""
		}
	}
	data, merr := tool_format.marshal_overlay(overlay, context.temp_allocator)
	if merr != nil {
		fmt.eprintf("gate: marshal overlay: %v\n", merr)
		return "", false
	}
	f, ferr := os.create_temp_file("", "onaz-wasm-overlay-*.json")
	if ferr != nil {
		fmt.eprintf("gate: create overlay: %s\n", ferr)
		return "", false
	}
	file_path := os.name(f)
	path_clone, cerr := strings.clone(file_path, allocator)
	if cerr != nil {
		_ = os.close(f)
		fmt.eprintf("gate: clone overlay path failed\n")
		return "", false
	}
	if err := os.close(f); err != nil {
		delete(path_clone, allocator)
		fmt.eprintf("gate: close overlay: %s\n", err)
		return "", false
	}
	if err := os.write_entire_file(path_clone, data); err != nil {
		_ = os.remove(path_clone)
		delete(path_clone, allocator)
		fmt.eprintf("gate: write overlay: %s\n", err)
		return "", false
	}
	return path_clone, true
}

wasm_args :: proc(root: string, pkg_path: string, overlay_path: string, allocator := context.allocator) -> []string {
	args: [dynamic]string
	args.allocator = allocator
	defer delete(args)
	append(&args, "odin", "check", pkg_path, fmt.tprintf("-collection:onaz=%s", collection_root(root)))
	append(&args, "-no-entry-point", fmt.tprintf("-target:%s", WASM_TARGET))
	append(&args, fmt.tprintf("-overlay:%s", overlay_path))
	for flag in strings.fields(VET) {
		append(&args, flag)
	}
	result := make([]string, len(args), allocator)
	copy(result, args[:])
	return result
}

// run_gate runs the check (or test) command for each selected
// package, once per target (native only when targets is empty).
// It prints one progress line per command, keeps going after a
// failure, and returns 1 when any command failed.
run_gate :: proc(root: string, pkgs: []Pkg, testing_mode: bool, targets: []string, allocator := context.allocator) -> int {
	failures := 0
	run_count := 0
	if testing_mode {
		cache_limit.limit_cache()
	}
	targets := targets
	if len(targets) == 0 {
		targets = {""}
	}
	skip_smoke := testing_mode && skip_compositor_requested()
	if skip_smoke {
		fmt.printf("gate: %s set: platform tests run without WAYLAND_DISPLAY (compositor smoke skipped)\n", SKIP_ENV)
	}
	for pkg in pkgs {
		if testing_mode && !pkg.has_test {
			continue
		}
		for target in targets {
			run_count += 1
			label := pkg.dir
			if len(target) > 0 {
				label = fmt.tprintf("%s [%s]", pkg.dir, target)
			}
			fmt.printf("gate: %s %s\n", testing_mode ? "test" : "check", label)
			args := gate_args(root, pkg, testing_mode, target, allocator)
			code := run_command(args, child_env(pkg, skip_smoke))
			free_all(context.temp_allocator)
			if code != 0 {
				failures += 1
				fmt.eprintf("gate: FAIL %s (exit %d)\n", label, code)
			}
		}
	}
	if failures > 0 {
		fmt.printf("gate: %d of %d commands failed\n", failures, run_count)
		return 1
	}
	fmt.printf("gate: all %d commands passed (%d packages)\n", run_count, len(pkgs))
	return 0
}

gate_args :: proc(root: string, pkg: Pkg, testing_mode: bool, target: string, allocator := context.allocator) -> []string {
	args: [dynamic]string
	args.allocator = allocator
	defer delete(args)
	verb := testing_mode ? "test" : "check"
	append(&args, "odin", verb, pkg.dir, fmt.tprintf("-collection:onaz=%s", collection_root(root)))
	if !testing_mode && !pkg.is_main {
		append(&args, "-no-entry-point")
	}
	if len(target) > 0 {
		append(&args, fmt.tprintf("-target:%s", target))
	}
	for flag in strings.fields(VET) {
		append(&args, flag)
	}
	if testing_mode {
		// Only odin test has a build cache; odin check ignores the flag.
		append(&args, "-internal-cached", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-thread-count:6")
	}
	result := make([]string, len(args), allocator)
	copy(result, args[:])
	return result
}

run_command :: proc(args: []string, env: []string) -> int {
	proc_desc := os.Process_Desc{
		command = args,
		env     = env,
		stdout  = os.stdout,
		stderr  = os.stderr,
	}
	process, serr := os.process_start(proc_desc)
	if serr != nil {
		fmt.eprintf("gate: cannot start %s: %s\n", strings.join(args, " "), serr)
		return 1
	}
	state, werr := os.process_wait(process)
	if werr != nil {
		fmt.eprintf("gate: wait failed: %s\n", werr)
		return 1
	}
	delete(args, context.allocator)
	if !state.success {
		if state.exit_code != 0 {
			return state.exit_code
		}
		return 1
	}
	return 0
}
