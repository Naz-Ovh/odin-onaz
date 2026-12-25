#+build js
package bench_compare

VERIFY_ONLY :: #config(VERIFY_ONLY, false)

verify_only_from_args :: proc() -> bool {
	return VERIFY_ONLY
}
