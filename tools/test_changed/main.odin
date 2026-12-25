package main

// Runs the tests of changed packages only (just test-changed). A package is
// changed when its files, or any package it imports, differ from the last time
// its tests passed. tools/gate (just test) stays the full, unconditional run.

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:time"

BUILD_DIR :: "build"
RECORD_PATH :: "build/test-changed.record"

// TEST_FLAGS keeps every check of the test flags in tools/gate/main.odin.
// -o:none only shortens the build.
TEST_FLAGS :: "-collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6 -o:none"

SKIP_SMOKE_ENV :: "ONAZ_SKIP_COMPOSITOR_SMOKE"
SMOKE_PACKAGE :: "lib/platform"

main :: proc() {
	list_only := false
	for arg in os.args[1:] {
		if arg != "--list" {
			fmt.eprintln("usage: just test-changed [--list]")
			os.exit(2)
		}
		list_only = true
	}
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != nil {
		fmt.eprintln("test-changed: out of memory")
		os.exit(1)
	}
	ok := run(list_only, virtual.arena_allocator(&arena))
	virtual.arena_destroy(&arena)
	os.exit(0 if ok else 1)
}

// run tests every changed package and records each pass at once, so a
// cancelled run keeps its progress. It keeps going after a failure.
run :: proc(list_only: bool, allocator := context.allocator) -> bool {
	started := time.tick_now()
	pkgs, scan_err := scan_packages(".", allocator)
	if scan_err != nil {
		fmt.eprintfln("test-changed: cannot read the packages: %v", scan_err)
		return false
	}
	environment, smoke_skipped, env_err := smoke_environment(allocator)
	if env_err != nil {
		fmt.eprintfln("test-changed: cannot read the environment: %v", env_err)
		return false
	}
	for &pkg in pkgs {
		if smoke_skipped && pkg.dir == SMOKE_PACKAGE {
			pkg.settings = SKIP_SMOKE_ENV // A pass without the smoke test is a different pass.
		}
	}
	fingerprint_packages(pkgs, ODIN_VERSION + " " + ODIN_VERSION_HASH + " " + TEST_FLAGS, allocator)
	if err := os.make_directory_all(BUILD_DIR); err != nil && err != .Exist {
		fmt.eprintfln("test-changed: cannot create %s: %v", BUILD_DIR, err)
		return false
	}
	if err := load_record(RECORD_PATH, pkgs); err != nil {
		fmt.eprintfln("test-changed: cannot read %s: %v", RECORD_PATH, err)
		return false
	}

	total, changed := 0, 0
	for pkg in pkgs {
		total += int(pkg.has_test)
		changed += int(is_changed(pkg))
	}
	scan_ms := time.duration_milliseconds(time.tick_since(started))
	fmt.printfln("test-changed: %d of %d packages changed (scanned in %.0f ms)", changed, total, scan_ms)

	done, failed := 0, 0
	for &pkg in pkgs {
		if !is_changed(pkg) {
			continue
		}
		done += 1
		fmt.printfln("test-changed: [%d/%d] %s", done, changed, pkg.dir)
		if list_only {
			continue
		}
		if !test_package(pkg.dir, environment if pkg.settings != "" else nil, allocator) {
			failed += 1
			fmt.eprintfln("test-changed: FAIL %s", pkg.dir)
			continue
		}
		pkg.passed = pkg.fingerprint
		if err := save_record(RECORD_PATH, pkgs); err != nil {
			fmt.eprintfln("test-changed: cannot save %s: %v", RECORD_PATH, err)
			return false
		}
	}
	if list_only {
		return true
	}
	seconds := time.duration_seconds(time.tick_since(started))
	fmt.printfln("test-changed: %d passed, %d failed, %d unchanged in %.1f s", changed - failed, failed, total - changed, seconds)
	return failed == 0
}

is_changed :: proc(pkg: Package) -> bool {
	return pkg.has_test && pkg.passed != pkg.fingerprint
}

// smoke_environment returns the environment without WAYLAND_DISPLAY when the
// user asked to skip the live compositor tests, as tools/gate does.
@(require_results)
smoke_environment :: proc(allocator := context.allocator) -> (environment: []string, skipped: bool, err: os.Error) {
	value, found := os.lookup_env(SKIP_SMOKE_ENV, allocator)
	if !found || value == "" || value == "0" || value == "false" {
		return
	}
	kept := make([dynamic]string, allocator)
	for entry in os.environ(allocator) or_return {
		if !strings.has_prefix(entry, "WAYLAND_DISPLAY=") {
			append(&kept, entry)
		}
	}
	return kept[:], true, nil
}

// test_package runs odin test for one package. The binary name holds the
// process id, so it never collides with another run.
@(require_results)
test_package :: proc(dir: string, environment: []string, allocator := context.allocator) -> bool {
	command := make([dynamic]string, allocator)
	append(&command, "odin", "test", dir)
	append(&command, ..strings.fields(TEST_FLAGS, allocator))
	extension := ".exe" when ODIN_OS == .Windows else ".bin"
	append(&command, fmt.aprintf("-out:%s/test-changed-%d%s", BUILD_DIR, os.get_pid(), extension, allocator = allocator))
	process, start_err := os.process_start({command = command[:], env = environment, stdout = os.stdout, stderr = os.stderr})
	if start_err != nil {
		fmt.eprintfln("test-changed: cannot start odin: %v", start_err)
		return false
	}
	state, wait_err := os.process_wait(process)
	if wait_err != nil {
		fmt.eprintfln("test-changed: cannot wait for odin: %v", wait_err)
		return false
	}
	return state.success
}
