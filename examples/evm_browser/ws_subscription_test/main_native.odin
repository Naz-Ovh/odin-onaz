#+build !js
package main

import "core:fmt"

// Native-safe stub so the repository gate can type-check this suite package.
main :: proc() {
	fmt.println("ws_subscription_test: run ws_subscription_test/run_node.cjs for js_wasm32 subscription tests")
}
