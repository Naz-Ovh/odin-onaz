#+build !js
package main

import "core:fmt"

// Native-safe stub so the repository gate can type-check the opt-in test
// package. Run the JS/WASM suite with node provider_events_test/run_node.cjs.
main :: proc() {
	fmt.println("provider_events_test: run provider_events_test/run_node.cjs for js_wasm32 event tests")
}
