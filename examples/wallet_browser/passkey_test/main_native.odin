#+build !js
package main

// Native-safe stub for the repository gate; the Odin verifier module is
// js_wasm32-only and built by build_wasm.cjs for the opt-in Brave test.
main :: proc() {}
