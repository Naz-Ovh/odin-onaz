#+build !js
package main

// Native-safe stub so the repository gate can type-check the opt-in test
// package. Run the JS/WASM suite with node fetch_policy_test/run_node.cjs.
main :: proc() {}
