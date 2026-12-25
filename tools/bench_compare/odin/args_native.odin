#+build !js
package bench_compare

import "core:os"

verify_only_from_args :: proc() -> bool {
	for arg in os.args[1:] {
		if arg == "--verify-only" {
			return true
		}
	}
	return false
}
