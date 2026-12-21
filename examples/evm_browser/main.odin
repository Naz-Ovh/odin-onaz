#+build js
package main

import "base:runtime"
import "core:fmt"
import browser "onaz:chain/evm/rpc/browser"
import rpc "onaz:chain/evm/rpc"

EVMB_CLIENT :: #config(EVMB_CLIENT, false)

foreign import sample_lib "evm_sample"

foreign sample_lib {
	sample_config_url :: proc "contextless" (kind: i32, ptr: rawptr, cap: i32) -> i32 ---
	sample_config_provider :: proc "contextless" () -> i32 ---
	sample_signal_done :: proc "contextless" (ok: i32, completed: i32, failed: i32) ---
	sample_schedule_cancel_fetch :: proc "contextless" (delay_ms: i32) ---
	sample_schedule_cancel_ws :: proc "contextless" (delay_ms: i32) ---
}

URL_FETCH :: i32(0)
URL_FETCH_BIG :: i32(1)
URL_FETCH_500 :: i32(2)
URL_WS :: i32(3)
URL_TX :: i32(4)
URL_MAX :: 512
SMALL_RESPONSE_LIMIT :: u64(128)
OVERFLOW_LIMIT :: u64(max(i32)) + 1

RAW_CHAIN_ID :: `"0x7a69"`
RAW_BLOCK_NUMBER :: `"0x10"`
RAW_BALANCE :: `"0xde0b6b3a7640000"`
RAW_RPC_ERROR_DATA :: "0xbeef"

Sample :: struct {
	allocator:          runtime.Allocator,
	ok:                 bool,
	started:            bool,
	done:               bool,
	completed:          int,
	failed:             int,
	remaining:          int,
	fetch:              browser.Fetch_Adapter,
	fetch_big:          browser.Fetch_Adapter,
	fetch_500:          browser.Fetch_Adapter,
	ws:                 browser.Ws_Adapter,
	ws_big:             browser.Ws_Adapter,
	ws_fanout:          browser.Ws_Adapter,
	ws_bad:             browser.Ws_Adapter,
	provider:           browser.Provider_Adapter,
	has_provider:       bool,

	fetch_chain_id:     u64,
	fetch_block_id:     u64,
	fetch_error_id:     u64,
	fetch_balance_id:   u64,
	fetch_slow_id:      u64,
	fetch_slow_canceled: bool,
	fetch_big_id:       u64,
	fetch_500_id:       u64,
	fetch_chain_seen:   bool,

	ws_chain_id:        u64,
	ws_block_id:        u64,
	ws_balance_id:      u64,
	ws_slow_id:         u64,
	ws_slow_canceled:   bool,
	ws_close_id:        u64,
	ws_reconnect_id:    u64,
	ws_big_id:          u64,
	ws_chain_seen:      bool,
	ws_reconnect_started: bool,

	fanout_close_id:      u64,
	fanout_hold_id:       u64,
	fanout_events:        int,
	fanout_destroy_called: bool,

	ws_bad_object_id:     u64,
	ws_bad_method_id:     u64,
	ws_bad_json_id:       u64,
	ws_bad_reconnect_id:  u64,

	provider_chain_id:   u64,
	provider_block_id:   u64,
	provider_balance_id: u64,
	provider_slow_id:    u64,
	provider_reject_id:  u64,
	provider_chain_seen: bool,
}

sample_state: ^Sample

sample_read_url :: proc(kind: i32, buf: []u8) -> (string, bool) {
	n := sample_config_url(kind, raw_data(buf), i32(len(buf)))
	if n <= 0 || int(n) > len(buf) {
		return "", false
	}
	return string(buf[:int(n)]), true
}

sample_maybe_done :: proc(s: ^Sample) {
	if s.started && !s.done && s.remaining <= 0 {
		if s.fanout_events != 2 || !s.fanout_destroy_called || s.ws_fanout.state != nil {
			s.ok = false
			s.failed += 1
			fmt.eprintln("evm_browser: fail deferred fan-out destroy state")
		}
		s.done = true
		sample_signal_done(1 if s.ok else 0, i32(s.completed), i32(s.failed))
	}
}

sample_unexpected :: proc(s: ^Sample, label: string) {
	s.ok = false
	s.failed += 1
	fmt.eprintfln("evm_browser: unexpected %s", label)
}

sample_finish_job :: proc(s: ^Sample, label: string, passed: bool) {
	if passed {
		s.completed += 1
	} else {
		s.ok = false
		s.failed += 1
		fmt.eprintfln("evm_browser: fail %s", label)
	}
	s.remaining -= 1
	sample_maybe_done(s)
}

sample_expect_rpc_error :: proc(err: rpc.Error, code: i64, message, data: string) -> bool {
	switch e in err {
	case rpc.Rpc_Error:
		return e.code == code && e.message == message && e.data == data
	case rpc.Transport_Error, rpc.Decode_Error, nil:
		return false
	}
	return false
}

sample_start_fetch :: proc(s: ^Sample, a: ^browser.Fetch_Adapter, method, label: string) -> u64 {
	id, err := browser.fetch_adapter_begin(a, method)
	if err != nil {
		sample_finish_job(s, label, false)
		return 0
	}
	return id
}

sample_start_ws :: proc(s: ^Sample, a: ^browser.Ws_Adapter, method, label: string) -> u64 {
	id, err := browser.ws_adapter_begin(a, method)
	if err != nil {
		sample_finish_job(s, label, false)
		return 0
	}
	return id
}

sample_start_provider :: proc(s: ^Sample, a: ^browser.Provider_Adapter, method, label: string) -> u64 {
	id, err := browser.provider_adapter_begin(a, method)
	if err != nil {
		sample_finish_job(s, label, false)
		return 0
	}
	return id
}

sample_fetch_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	if event.id == s.fetch_slow_id {
		sample_unexpected(s, "fetch canceled reply")
		return
	}
	switch event.id {
	case s.fetch_chain_id:
		ok := event.err == nil && event.result == RAW_CHAIN_ID
		if ok {
			s.fetch_chain_seen = true
			if s.fetch_slow_id == 0 {
				slow, err := browser.fetch_adapter_begin(&s.fetch, "eth_fixture_slow")
				if err != nil {
					sample_unexpected(s, "fetch slow begin")
				} else {
					s.fetch_slow_id = slow
					sample_schedule_cancel_fetch(40)
				}
			}
		}
		sample_finish_job(s, "fetch eth_chainId", ok)
	case s.fetch_block_id:
		ok := event.err == nil && event.result == RAW_BLOCK_NUMBER && s.fetch_chain_seen
		sample_finish_job(s, "fetch out-of-order blockNumber", ok)
	case s.fetch_error_id:
		ok := sample_expect_rpc_error(event.err, -32001, "fixture rpc error", RAW_RPC_ERROR_DATA)
		sample_finish_job(s, "fetch RPC error object", ok)
	case s.fetch_balance_id:
		ok := event.err == nil && event.result == RAW_BALANCE
		sample_finish_job(s, "fetch cancel stale protection", ok)
	case:
		sample_unexpected(s, "fetch event id")
	}
}

sample_fetch_big_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	ok := event.id == s.fetch_big_id && event.err == rpc.Transport_Error.Response_Too_Large
	sample_finish_job(s, "fetch response byte limit", ok)
}

sample_fetch_500_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	ok := event.id == s.fetch_500_id && event.err == rpc.Transport_Error.Http_Status
	sample_finish_job(s, "fetch HTTP status failure", ok)
}

sample_ws_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	if event.id == s.ws_slow_id {
		sample_unexpected(s, "ws canceled reply")
		return
	}
	switch event.id {
	case s.ws_chain_id:
		ok := event.err == nil && event.result == RAW_CHAIN_ID
		if ok {
			s.ws_chain_seen = true
			if s.ws_slow_id == 0 {
				slow, err := browser.ws_adapter_begin(&s.ws, "eth_fixture_slow")
				if err != nil {
					sample_unexpected(s, "ws slow begin")
				} else {
					s.ws_slow_id = slow
					sample_schedule_cancel_ws(40)
				}
			}
		}
		sample_finish_job(s, "ws eth_chainId with notification", ok)
	case s.ws_block_id:
		ok := event.err == nil && event.result == RAW_BLOCK_NUMBER && s.ws_chain_seen
		sample_finish_job(s, "ws out-of-order blockNumber", ok)
	case s.ws_balance_id:
		ok := event.err == nil && event.result == RAW_BALANCE
		sample_finish_job(s, "ws cancel stale protection", ok)
	case s.ws_close_id:
		closed_ok := event.err == rpc.Transport_Error.Ws_Failed
		if closed_ok && !s.ws_reconnect_started {
			s.ws_reconnect_started = true
			id, err := browser.ws_adapter_begin(&s.ws, "eth_chainId")
			if err != nil {
				sample_finish_job(s, "ws reconnect begin", false)
			} else {
				s.ws_reconnect_id = id
			}
		} else if !closed_ok {
			sample_finish_job(s, "ws reconnect skipped after wrong close error", false)
		}
		sample_finish_job(s, "ws server close fails pending", closed_ok)
	case s.ws_reconnect_id:
		ok := event.err == nil && event.result == RAW_CHAIN_ID
		sample_finish_job(s, "ws reconnect after close", ok)
	case:
		sample_unexpected(s, "ws event id")
	}
}

sample_ws_big_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	ok := event.id == s.ws_big_id && event.err == rpc.Transport_Error.Response_Too_Large
	sample_finish_job(s, "ws response byte limit", ok)
}

sample_fanout_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	known := event.id == s.fanout_close_id || event.id == s.fanout_hold_id
	if !known {
		sample_unexpected(s, "ws fanout event id")
		return
	}
	s.fanout_events += 1
	if !s.fanout_destroy_called {
		s.fanout_destroy_called = true
		browser.ws_adapter_destroy(&s.ws_fanout)
	}
	ok := event.err == rpc.Transport_Error.Ws_Failed
	sample_finish_job(s, "ws fail-all callback during destroy", ok)
}

sample_bad_ws_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	switch event.id {
	case s.ws_bad_object_id:
		passed := event.err == rpc.Transport_Error.Ws_Failed
		if passed {
			id, err := browser.ws_adapter_begin(&s.ws_bad, "eth_fixture_bad_method")
			if err != nil {
				sample_finish_job(s, "ws malformed method begin", false)
			} else {
				s.ws_bad_method_id = id
			}
		} else {
			sample_finish_job(s, "ws malformed method skipped", false)
			sample_finish_job(s, "ws malformed json skipped", false)
			sample_finish_job(s, "ws malformed final reconnect skipped", false)
		}
		sample_finish_job(s, "ws id-less malformed object closes channel", passed)
	case s.ws_bad_method_id:
		passed := event.err == rpc.Transport_Error.Ws_Failed
		if passed {
			id, err := browser.ws_adapter_begin(&s.ws_bad, "eth_fixture_bad_json")
			if err != nil {
				sample_finish_job(s, "ws malformed json begin", false)
			} else {
				s.ws_bad_json_id = id
			}
		} else {
			sample_finish_job(s, "ws malformed json skipped", false)
			sample_finish_job(s, "ws malformed final reconnect skipped", false)
		}
		sample_finish_job(s, "ws id-less non-string method closes channel", passed)
	case s.ws_bad_json_id:
		passed := event.err == rpc.Transport_Error.Ws_Failed
		if passed {
			id, err := browser.ws_adapter_begin(&s.ws_bad, "eth_chainId")
			if err != nil {
				sample_finish_job(s, "ws malformed final reconnect begin", false)
			} else {
				s.ws_bad_reconnect_id = id
			}
		} else {
			sample_finish_job(s, "ws malformed final reconnect skipped", false)
		}
		sample_finish_job(s, "ws invalid json closes channel", passed)
	case s.ws_bad_reconnect_id:
		ok := event.err == nil && event.result == RAW_CHAIN_ID
		sample_finish_job(s, "ws reconnect after malformed frames", ok)
	case:
		sample_unexpected(s, "ws malformed event id")
	}
}

sample_provider_event :: proc(user: rawptr, event: browser.Adapter_Event) {
	s := (^Sample)(user)
	if event.id == s.provider_slow_id {
		sample_unexpected(s, "provider canceled reply")
		return
	}
	switch event.id {
	case s.provider_chain_id:
		ok := event.err == nil && event.result == RAW_CHAIN_ID
		if ok {
			s.provider_chain_seen = true
		}
		sample_finish_job(s, "provider eth_chainId", ok)
	case s.provider_block_id:
		ok := event.err == nil && event.result == RAW_BLOCK_NUMBER && s.provider_chain_seen
		sample_finish_job(s, "provider out-of-order blockNumber", ok)
	case s.provider_balance_id:
		ok := event.err == nil && event.result == RAW_BALANCE
		sample_finish_job(s, "provider cancel stale protection", ok)
	case s.provider_reject_id:
		ok := sample_expect_rpc_error(event.err, 4001, "User rejected", "0x")
		sample_finish_job(s, "provider rejection error mapping", ok)
	case:
		sample_unexpected(s, "provider event id")
	}
}

@(export, link_name="onaz_evm_sample_cancel_fetch")
sample_cancel_fetch_slow :: proc() {
	s := sample_state
	if s == nil || s.fetch_slow_id == 0 || s.fetch_slow_canceled {
		return
	}
	s.fetch_slow_canceled = true
	if !browser.fetch_adapter_cancel(&s.fetch, s.fetch_slow_id) {
		sample_unexpected(s, "fetch cancel returned false")
	}
}

@(export, link_name="onaz_evm_sample_cancel_ws")
sample_cancel_ws_slow :: proc() {
	s := sample_state
	if s == nil || s.ws_slow_id == 0 || s.ws_slow_canceled {
		return
	}
	s.ws_slow_canceled = true
	if !browser.ws_adapter_cancel(&s.ws, s.ws_slow_id) {
		sample_unexpected(s, "ws cancel returned false")
	}
}

@(export, link_name="onaz_evm_sample_shutdown")
sample_shutdown :: proc() {
	s := sample_state
	if s == nil {
		return
	}
	browser.fetch_adapter_destroy(&s.fetch)
	browser.fetch_adapter_destroy(&s.fetch_big)
	browser.fetch_adapter_destroy(&s.fetch_500)
	browser.ws_adapter_destroy(&s.ws)
	browser.ws_adapter_destroy(&s.ws_big)
	browser.ws_adapter_destroy(&s.ws_fanout)
	browser.ws_adapter_destroy(&s.ws_bad)
	browser.provider_adapter_destroy(&s.provider)
	when EVMB_CLIENT {
		sample_api_destroy(s)
	}
	alloc := s.allocator
	free(s, alloc)
	sample_state = nil
}

sample_fail_init :: proc(s: ^Sample, label: string) {
	s.ok = false
	s.failed += 1
	s.done = true
	fmt.eprintfln("evm_browser: init failed: %s", label)
	sample_signal_done(0, i32(s.completed), i32(s.failed))
}

sample_check_bounds :: proc(s: ^Sample, fetch_url, ws_url: string) -> bool {
	_, over_fetch := browser.fetch_adapter_init(fetch_url, browser.Adapter_Options{max_response_bytes = OVERFLOW_LIMIT}, s.allocator)
	if over_fetch != rpc.Decode_Error.Overflow {
		sample_fail_init(s, "fetch response bound must reject > i32")
		return false
	}
	_, over_ws := browser.ws_adapter_init(ws_url, browser.Adapter_Options{max_pending_bytes = OVERFLOW_LIMIT}, s.allocator)
	if over_ws != rpc.Decode_Error.Overflow {
		sample_fail_init(s, "ws pending bound must reject > i32")
		return false
	}
	_, over_provider := browser.provider_adapter_init(browser.Adapter_Options{max_pending_bytes = OVERFLOW_LIMIT}, s.allocator)
	if over_provider != rpc.Decode_Error.Overflow {
		sample_fail_init(s, "provider pending bound must reject > i32")
		return false
	}
	return true
}

sample_init_fetch :: proc(s: ^Sample, fetch_url, big_url, status_url: string) -> bool {
	fetch_opts := browser.Adapter_Options{user = s, on_event = sample_fetch_event}
	big_opts := browser.Adapter_Options{
		user               = s,
		on_event           = sample_fetch_big_event,
		max_response_bytes = SMALL_RESPONSE_LIMIT,
	}
	status_opts := browser.Adapter_Options{user = s, on_event = sample_fetch_500_event}

	fetch, ferr := browser.fetch_adapter_init(fetch_url, fetch_opts, s.allocator)
	if ferr != nil {
		sample_fail_init(s, "fetch adapter")
		return false
	}
	s.fetch = fetch
	big, big_err := browser.fetch_adapter_init(big_url, big_opts, s.allocator)
	if big_err != nil {
		sample_fail_init(s, "fetch big adapter")
		return false
	}
	s.fetch_big = big
	status, status_err := browser.fetch_adapter_init(status_url, status_opts, s.allocator)
	if status_err != nil {
		sample_fail_init(s, "fetch status adapter")
		return false
	}
	s.fetch_500 = status
	return true
}

sample_init_ws :: proc(s: ^Sample, ws_url: string) -> bool {
	ws_opts := browser.Adapter_Options{user = s, on_event = sample_ws_event}
	big_opts := browser.Adapter_Options{
		user               = s,
		on_event           = sample_ws_big_event,
		max_response_bytes = SMALL_RESPONSE_LIMIT,
	}
	fanout_opts := browser.Adapter_Options{user = s, on_event = sample_fanout_event}
	bad_opts := browser.Adapter_Options{user = s, on_event = sample_bad_ws_event}

	ws, werr := browser.ws_adapter_init(ws_url, ws_opts, s.allocator)
	if werr != nil {
		sample_fail_init(s, "ws adapter")
		return false
	}
	s.ws = ws
	big, big_err := browser.ws_adapter_init(ws_url, big_opts, s.allocator)
	if big_err != nil {
		sample_fail_init(s, "ws big adapter")
		return false
	}
	s.ws_big = big
	fanout, fanout_err := browser.ws_adapter_init(ws_url, fanout_opts, s.allocator)
	if fanout_err != nil {
		sample_fail_init(s, "ws fanout adapter")
		return false
	}
	s.ws_fanout = fanout
	bad, bad_err := browser.ws_adapter_init(ws_url, bad_opts, s.allocator)
	if bad_err != nil {
		sample_fail_init(s, "ws malformed adapter")
		return false
	}
	s.ws_bad = bad
	return true
}

sample_init_provider :: proc(s: ^Sample) -> bool {
	if sample_config_provider() != 0 {
		opts := browser.Adapter_Options{user = s, on_event = sample_provider_event}
		provider, perr := browser.provider_adapter_init(opts, s.allocator)
		if perr != nil {
			sample_fail_init(s, "provider adapter")
			return false
		}
		s.provider = provider
		s.has_provider = true
		return true
	}
	absent, absent_err := browser.provider_adapter_init(browser.Adapter_Options{}, s.allocator)
	_ = absent
	if absent_err != rpc.Transport_Error.Not_Configured {
		sample_fail_init(s, "provider absence should be Not_Configured")
		return false
	}
	return true
}

sample_submit_provider_jobs :: proc(s: ^Sample) {
	s.provider_chain_id = sample_start_provider(s, &s.provider, "eth_chainId", "begin provider eth_chainId")
	s.provider_block_id = sample_start_provider(s, &s.provider, "eth_blockNumber", "begin provider eth_blockNumber")
	slow_provider, slow_err := browser.provider_adapter_begin(&s.provider, "eth_fixture_slow")
	if slow_err != nil {
		sample_unexpected(s, "provider slow begin")
	} else {
		s.provider_slow_id = slow_provider
		if !browser.provider_adapter_cancel(&s.provider, slow_provider) {
			sample_unexpected(s, "provider cancel returned false")
		}
	}
	s.provider_balance_id = sample_start_provider(s, &s.provider, "eth_getBalance", "begin provider eth_getBalance")
	s.provider_reject_id = sample_start_provider(s, &s.provider, "eth_fixture_reject", "begin provider reject")
}

sample_submit_jobs :: proc(s: ^Sample) {
	s.fetch_chain_id = sample_start_fetch(s, &s.fetch, "eth_chainId", "begin fetch eth_chainId")
	s.fetch_block_id = sample_start_fetch(s, &s.fetch, "eth_blockNumber", "begin fetch eth_blockNumber")
	s.fetch_error_id = sample_start_fetch(s, &s.fetch, "eth_fixture_rpcError", "begin fetch rpcError")
	s.fetch_balance_id = sample_start_fetch(s, &s.fetch, "eth_getBalance", "begin fetch eth_getBalance")
	s.fetch_big_id = sample_start_fetch(s, &s.fetch_big, "eth_chainId", "begin fetch big")
	s.fetch_500_id = sample_start_fetch(s, &s.fetch_500, "eth_chainId", "begin fetch status")

	s.ws_chain_id = sample_start_ws(s, &s.ws, "eth_chainId", "begin ws eth_chainId")
	s.ws_block_id = sample_start_ws(s, &s.ws, "eth_blockNumber", "begin ws eth_blockNumber")
	s.ws_balance_id = sample_start_ws(s, &s.ws, "eth_getBalance", "begin ws eth_getBalance")
	s.ws_close_id = sample_start_ws(s, &s.ws, "eth_fixture_close", "begin ws close")
	s.ws_big_id = sample_start_ws(s, &s.ws_big, "eth_fixture_big", "begin ws big")
	s.fanout_close_id = sample_start_ws(s, &s.ws_fanout, "eth_fixture_fanout_close", "begin ws fanout close")
	s.fanout_hold_id = sample_start_ws(s, &s.ws_fanout, "eth_fixture_hold", "begin ws fanout hold")
	s.ws_bad_object_id = sample_start_ws(s, &s.ws_bad, "eth_fixture_bad_object", "begin ws bad object")
	if s.ws_bad_object_id == 0 {
		sample_finish_job(s, "ws bad method skipped", false)
		sample_finish_job(s, "ws bad json skipped", false)
		sample_finish_job(s, "ws bad reconnect skipped", false)
	}
	if s.has_provider {
		sample_submit_provider_jobs(s)
	}
}

main :: proc() {
	fmt.println("evm_browser: starting js_wasm32 sample")
	s := new(Sample)
	if s == nil {
		sample_signal_done(0, 0, 1)
		return
	}
	s^ = Sample{allocator = context.allocator, ok = true}
	sample_state = s

	url_buffers: [4][URL_MAX]u8
	fetch_url, fetch_ok := sample_read_url(URL_FETCH, url_buffers[0][:])
	big_url, big_ok := sample_read_url(URL_FETCH_BIG, url_buffers[1][:])
	status_url, status_ok := sample_read_url(URL_FETCH_500, url_buffers[2][:])
	ws_url, ws_ok := sample_read_url(URL_WS, url_buffers[3][:])
	if !fetch_ok || !big_ok || !status_ok || !ws_ok {
		sample_fail_init(s, "missing host URLs")
		return
	}
	if !sample_check_bounds(s, fetch_url, ws_url) {
		return
	}
	if !sample_init_fetch(s, fetch_url, big_url, status_url) {
		return
	}
	if !sample_init_ws(s, ws_url) {
		return
	}
	if !sample_init_provider(s) {
		return
	}
	when EVMB_CLIENT {
		tx_buf: [URL_MAX]u8
		tx_url, tx_ok := sample_read_url(URL_TX, tx_buf[:])
		if !tx_ok {
			sample_fail_init(s, "missing host signed tx URL")
			return
		}
		if !sample_api_init(s, tx_url) {
			return
		}
	}

	s.remaining = 18
	if s.has_provider {
		s.remaining += 4
	}
	when EVMB_CLIENT {
		s.remaining += 5
	}
	sample_submit_jobs(s)
	when EVMB_CLIENT {
		sample_api_submit(s)
	}
	s.started = true
	sample_maybe_done(s)
}
