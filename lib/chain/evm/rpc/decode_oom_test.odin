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

@(test)
test_decode_repeated_logs_oom_sweep :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_byte(&b, '[')
	for i in 0 ..< 40 {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, HARD_LOG_JSON)
	}
	strings.write_byte(&b, ']')
	hard_oom_sweep(t, .Logs, strings.to_string(b))
}

@(test)
test_decode_repeated_block_transactions_oom_sweep :: proc(t: ^testing.T) {
	prefix := HARD_BLOCK_JSON[:len(HARD_BLOCK_JSON) - len(HARD_TX_JSON) - 2]
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	strings.write_string(&b, prefix)
	for i in 0 ..< 40 {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, HARD_TX_JSON)
	}
	strings.write_string(&b, "]}")
	hard_oom_sweep(t, .Block, strings.to_string(b))
}
