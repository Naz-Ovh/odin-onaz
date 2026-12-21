package evm_rpc

@(private, require_results)
async_policy_add_saturating :: proc(a, b: u64) -> u64 {
	if b > max(u64) - a {
		return max(u64)
	}
	return a + b
}

@(private, require_results)
async_policy_mix :: proc(x: u64) -> u64 {
	z := x + u64(0x9E3779B97F4A7C15)
	z = (z ~ (z >> 30)) * u64(0xBF58476D1CE4E5B9)
	z = (z ~ (z >> 27)) * u64(0x94D049BB133111EB)
	return z ~ (z >> 31)
}

// async_policy_backoff_delay computes min(cap, base * 2^retry_index) without
// overflow; retry_index is the retry ordinal (0 for first retry). When jitter
// seed is nonzero, deterministic additive jitter in [0, delay/4] is applied
// from seed, logical_id and retry_index, still saturated to cap.
@(require_results)
async_policy_backoff_delay :: proc(base, cap: u64, retry_index: u32, jitter, logical_id: u64) -> u64 {
	if base == 0 {
		return 0
	}
	if cap < base {
		return cap
	}
	delay := base
	remaining := retry_index
	for remaining > 0 {
		if delay > cap / 2 {
			delay = cap
			break
		}
		delay *= 2
		remaining -= 1
	}
	if delay > cap {
		delay = cap
	}
	if jitter == 0 || delay == 0 {
		return delay
	}
	span := delay / 4
	mixed := async_policy_mix(
		jitter ~ (logical_id * u64(0x9E3779B97F4A7C15)) ~
		(u64(retry_index) * u64(0xBF58476D1CE4E5B9)),
	)
	extra := mixed % (span + 1)
	if extra > cap - delay {
		return cap
	}
	return delay + extra
}

// async_policy_method_retryable is the strict retry/failover allowlist. It
// matches exact idempotent read methods only; mutating, subscription,
// interactive and unknown methods return false.
@(require_results)
async_policy_method_retryable :: proc(method: string) -> bool {
	switch method {
	case "eth_chainId",
		"eth_blockNumber",
		"eth_gasPrice",
		"eth_maxPriorityFeePerGas",
		"eth_feeHistory",
		"eth_getBalance",
		"eth_getTransactionCount",
		"eth_call",
		"eth_estimateGas",
		"eth_getCode",
		"eth_getStorageAt",
		"eth_getLogs",
		"eth_getBlockByNumber",
		"eth_getBlockByHash",
		"eth_getBlockReceipts",
		"eth_getTransactionByHash",
		"eth_getTransactionReceipt",
		"eth_getBlockTransactionCountByNumber",
		"eth_getBlockTransactionCountByHash",
		"eth_getUncleByBlockNumberAndIndex",
		"eth_getUncleByBlockHashAndIndex",
		"eth_getUncleCountByBlockNumber",
		"eth_getUncleCountByBlockHash",
		"eth_getProof",
		"eth_syncing",
		"eth_mining",
		"eth_hashrate",
		"eth_protocolVersion",
		"eth_coinbase",
		"net_version",
		"net_listening",
		"web3_clientVersion":
		return true
	case:
		return false
	}
}

// async_policy_error_is_transient admits only the explicit transient transport
// failures Http_Failed and Ws_Failed. HTTP status, custom, decode, RPC, local
// queue and size failures are terminal and never trigger retry/failover.
@(require_results)
async_policy_error_is_transient :: proc(err: Error) -> bool {
	if err == nil {
		return false
	}
	switch e in err {
	case Transport_Error:
		switch e {
		case .Http_Failed, .Ws_Failed:
			return true
		case .None,
			.Not_Configured,
			.Not_Found,
			.Custom_Failed,
			.Http_Status,
			.Response_Too_Large,
			.Unsupported_Transport,
			.Mock_Response_Invalid,
			.Subscription_Queue_Full,
			.Subscription_Not_Found:
			return false
		}
		return false
	case Rpc_Error, Decode_Error:
		return false
	}
	return false
}

@(private, require_results)
async_policy_endpoint_usable :: proc(endpoint: Async_Policy_Endpoint, chain_id: u64) -> bool {
	return endpoint.verified && endpoint.chain_id == chain_id
}

@(private, require_results)
async_policy_next_endpoint :: proc(options: ^Async_Policy_Options, current_index: int) -> (int, bool) {
	n := len(options.endpoints)
	if n == 0 || current_index < 0 || current_index >= n {
		return 0, false
	}
	idx := current_index
	for _ in 0 ..< n {
		idx += 1
		if idx == n {
			idx = 0
		}
		if async_policy_endpoint_usable(options.endpoints[idx], options.chain_id) {
			return idx, true
		}
	}
	return 0, false
}
