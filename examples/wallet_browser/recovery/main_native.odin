#+build !js
package main

import "core:fmt"

// Native-safe stub so the repository gate type-checks the recovery example.
// The browser test is js_wasm32-only; see README.md for the Brave MV3 runner.
main :: proc() {
	fmt.println("wallet_browser_recovery: build with -target:js_wasm32; see README.md")
}
