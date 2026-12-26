package client

import types "onaz:chain/evm/types"

// Shared private helpers for the high-level EVM client package.

@(private, require_results)
json_depth_ok :: proc(raw: string, limit: int) -> bool {
	depth := 0
	in_string := false
	escaped := false
	for i in 0 ..< len(raw) {
		c := raw[i]
		if in_string {
			if escaped {
				escaped = false
			} else if c == '\\' {
				escaped = true
			} else if c == '"' {
				in_string = false
			}
			continue
		}
		switch c {
		case '"':
			in_string = true
		case '{', '[':
			depth += 1
			if depth > limit {
				return false
			}
		case '}', ']':
			if depth > 0 {
				depth -= 1
			}
		}
	}
	return true
}

@(private, require_results)
client_invalid_params :: proc() -> Error {
	return Error(Client_Error.Invalid_Params)
}

@(private, require_results)
chain_changed_error :: proc() -> Error {
	return Error(Eip1193_Error{code = EIP1193_INVALID_PARAMS, message = "Chain changed"})
}

@(private, require_results)
add_clamped_u64 :: proc(a, b: u64) -> u64 {
	if b > max(u64) - a {
		return max(u64)
	}
	return a + b
}

@(private, require_results)
tracker_now :: proc(now: ^u64, now_ms: u64) -> u64 {
	if now_ms > now^ {
		now^ = now_ms
	}
	return now^
}

@(private, require_results)
optional_equal :: proc(a, b: Maybe($T)) -> bool {
	av, aok := a.?
	bv, bok := b.?
	if aok != bok {
		return false
	}
	return !aok || av == bv
}

@(private, require_results)
check_scope_basic :: proc(
	c: ^Client,
	caller: Wallet_Caller,
	origin: string,
	signer: types.Address,
) -> Error {
	if c == nil {
		return Error(Client_Error.Null_Client)
	}
	if err := check_caller(caller); err != nil {
		return err
	}
	if caller.origin != origin {
		return unauthorized()
	}
	active, has_signer := client_signer_address(c)
	if !has_signer || active != signer {
		return unauthorized()
	}
	return require_origin_account(caller, false, signer)
}
