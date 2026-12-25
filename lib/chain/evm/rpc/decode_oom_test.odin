package evm_rpc

import "core:strings"
import "core:testing"

@(test)
test_decode_large_logs_oom_sweep :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	for i in 0 ..< 120 {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, HARD_LOG_JSON)
	}
	strings.write_byte(&b, ']')
	raw := strings.to_string(b)
	testing.expect(t, len(raw) >= 32 * 1024)
	hard_oom_sweep(t, .Logs, raw)
}
