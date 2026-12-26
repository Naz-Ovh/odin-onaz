// Fetches the pinned C sources of the native bindings and builds their
// static archives (just native-libs). Run from the repo root:
//   odin run tools/native_libs -collection:onaz=lib -- [all|js|secp256k1]
// Exit codes: 0 success, 1 a target failed, 2 bad usage.
package main

import "core:fmt"
@(require) import "core:mem"
import vmem "core:mem/virtual"
import "core:os"

USAGE :: "usage: native_libs [all|js|secp256k1]"

// BUILD_CACHE_DIR is where `odin build -internal-cached` keeps finished builds.
BUILD_CACHE_DIR :: ".odin-cache"

main :: proc() {
	when ODIN_DEBUG {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		context.allocator = mem.tracking_allocator(&track)
		code := run(os.args[1:])
		for _, entry in track.allocation_map {
			fmt.eprintfln("native_libs: leaked %d bytes at %v", entry.size, entry.location)
		}
		mem.tracking_allocator_destroy(&track)
		os.exit(code)
	} else {
		os.exit(run(os.args[1:]))
	}
}

// run processes every selected target and returns the exit code.
run :: proc(args: []string) -> int {
	choice := len(args) == 0 ? "all" : args[0]
	known := choice == "all"
	for pin in PINS {
		known ||= pin.target == choice
	}
	if len(args) > 1 || !known {
		fmt.eprintln(USAGE)
		return 2
	}
	code := 0
	// Odin's build cache does not notice a changed C library.
	defer if err := os.remove_all(BUILD_CACHE_DIR); err != nil && err != .Not_Exist {
		fmt.eprintfln("native_libs: delete %s yourself: %v", BUILD_CACHE_DIR, err)
	}
	for pin in PINS {
		if choice == "all" || pin.target == choice {
			if !build_target(pin) {
				code = 1
			}
		}
	}
	return code
}

// build_target makes the target's source present and runs its build script.
// Everything it allocates lives in one arena, released on return.
build_target :: proc(pin: Pin) -> bool {
	arena: vmem.Arena
	if err := vmem.arena_init_growing(&arena); err != nil {
		fmt.eprintfln("native_libs: %s: out of memory: %v", pin.target, err)
		return false
	}
	defer vmem.arena_destroy(&arena)
	allocator := vmem.arena_allocator(&arena)

	// Checked first so a run outside the repo root downloads nothing.
	if !os.exists(build_script(pin)) {
		fmt.eprintfln("native_libs: %s: %s not found; run from the repository root", pin.target, build_script(pin))
		return false
	}
	if !source_overridden(pin, allocator) {
		if !os.exists(pin.source_dir) {
			fmt.printfln("native_libs: %s: downloading %s", pin.target, pin.url)
			if err := fetch_source(pin, allocator); err != nil {
				fmt.eprintfln("native_libs: %s: cannot fetch source: %v", pin.target, err)
				return false
			}
		}
		// The script inherits this, so PINS alone decides the source folder.
		if err := os.set_env(pin.env[0], pin.source_dir); err != nil {
			fmt.eprintfln("native_libs: %s: cannot set %s: %v", pin.target, pin.env[0], err)
			return false
		}
	}
	return run_build_script(pin)
}

// source_overridden reports whether the user chose their own source directory
// through one of the pin's environment variables.
source_overridden :: proc(pin: Pin, allocator := context.allocator) -> bool {
	for name in pin.env {
		value := os.get_env(name, allocator)
		defer delete(value, allocator)
		if len(value) > 0 {
			return true
		}
	}
	return false
}

build_script :: proc(pin: Pin) -> string {
	when ODIN_OS == .Windows {
		return pin.build_ps1
	} else {
		return pin.build_sh
	}
}

// run_build_script runs the package's build script with its output visible.
run_build_script :: proc(pin: Pin) -> bool {
	script := build_script(pin)
	when ODIN_OS == .Windows {
		command := []string{"pwsh", "-NoLogo", "-NoProfile", "-File", script}
	} else {
		command := []string{"sh", script}
	}
	process, start_err := os.process_start({command = command, stdout = os.stdout, stderr = os.stderr})
	if start_err != nil {
		fmt.eprintfln("native_libs: %s: cannot start %s: %v", pin.target, command[0], start_err)
		return false
	}
	state, wait_err := os.process_wait(process)
	if wait_err != nil {
		fmt.eprintfln("native_libs: %s: waiting for %s failed: %v", pin.target, script, wait_err)
		return false
	}
	if !state.success {
		fmt.eprintfln("native_libs: %s: %s failed (exit %d)", pin.target, script, state.exit_code)
		return false
	}
	return true
}
