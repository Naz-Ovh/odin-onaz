#+build !js
package main

import "core:fmt"

// Native-safe stub so the repository gate can type-check the example. The
// browser adapters are js_wasm32-only; see README.md for the WASM build.
main :: proc() {
	fmt.println("evm_browser: build with -target:js_wasm32; see examples/evm_browser/README.md")
}
