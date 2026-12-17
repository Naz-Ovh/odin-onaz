package sui_rpc

import "core:strings"
import "core:time"
import sui "onaz:chain/sui/core"

// select_gas_coins pages suix_getCoins for SUI coins owned by owner and
// returns gas coin references whose total balance covers budget. It stops
// as soon as the accumulated balance is sufficient and returns
// Operation_Error.Insufficient_Balance if all pages are exhausted first.
@(require_results)
select_gas_coins :: proc(
	c: ^Client,
	owner: sui.Address,
	budget: u64,
	allocator := context.allocator,
) -> ([]sui.Object_Ref, Error) {
	selected := make([dynamic]sui.Object_Ref, 0, 4, allocator)
	success := false
	defer if !success {
		delete(selected)
	}
	cursor := ""
	cursor_owned := false
	defer if cursor_owned && len(cursor) > 0 {
		delete(cursor, allocator)
	}
	total: u64 = 0
	for {
		page, err := get_coins(c, owner, DEFAULT_COIN_TYPE, cursor, GAS_COIN_PAGE_LIMIT, allocator)
		if err != nil {
			return nil, err
		}
		done := false
		page_err: Error = nil
		for coin in page.data {
			if total > max(u64) - coin.balance {
				page_err = Operation_Error.Overflow
				break
			}
			total += coin.balance
			digest, derr := parse_object_digest(coin.digest)
			if derr != nil {
				page_err = derr
				break
			}
			ref := sui.Object_Ref{
				object_id = coin.coin_object_id,
				version   = coin.version,
				digest    = digest,
			}
			if _, aerr := append(&selected, ref); aerr != nil {
				page_err = Decode_Error.Allocation_Failed
				break
			}
			if total >= budget {
				done = true
				break
			}
		}
		if page_err != nil {
			coin_page_destroy(&page, allocator)
			return nil, page_err
		}
		if done {
			coin_page_destroy(&page, allocator)
			success = true
			return selected[:], nil
		}
		has_more := page.has_next_page
		if has_more {
			next_cursor, has_cursor := page.next_cursor.?
			if !has_cursor || len(next_cursor) == 0 {
				has_more = false
			} else {
				cloned, cerr := strings.clone(next_cursor, allocator)
				if cerr != nil {
					coin_page_destroy(&page, allocator)
					return nil, Decode_Error.Allocation_Failed
				}
				if cursor_owned {
					delete(cursor, allocator)
				}
				cursor = cloned
				cursor_owned = true
			}
		}
		coin_page_destroy(&page, allocator)
		if !has_more {
			return nil, Operation_Error.Insufficient_Balance
		}
	}
}

// pay_sui_and_execute composes core's pay_sui with reference gas price,
// gas coin selection, BCS encoding, dry run, signing and execution. It
// returns Operation_Error.Dry_Run_Failed if the dry run reports failure.
// The local copy of keypair is wiped before returning.
@(require_results)
pay_sui_and_execute :: proc(
	c: ^Client,
	keypair: sui.Keypair,
	recipient: sui.Address,
	amount: u64,
	gas_budget := DEFAULT_GAS_BUDGET,
	allocator := context.allocator,
) -> (Transaction_Block_Result, Error) {
	kp := keypair
	defer sui.keypair_wipe(&kp)
	if amount > max(u64) - gas_budget {
		return {}, Operation_Error.Overflow
	}
	gas_price, gerr := get_reference_gas_price(c, allocator)
	if gerr != nil {
		return {}, gerr
	}
	gas_coins, serr := select_gas_coins(c, kp.address, amount + gas_budget, allocator)
	if serr != nil {
		return {}, serr
	}
	defer delete(gas_coins, allocator)
	tx, tx_err := sui.pay_sui(kp.address, recipient, amount, gas_coins, gas_price, gas_budget, allocator)
	if tx_err != .None {
		return {}, tx_err
	}
	defer sui.transaction_data_destroy(&tx, allocator)
	tx_bytes, berr := sui.transaction_bytes(tx, allocator)
	if berr != .None {
		return {}, berr
	}
	defer delete(tx_bytes, allocator)
	dry, derr := dry_run_transaction_block(c, tx_bytes, allocator)
	if derr != nil {
		return {}, derr
	}
	defer dry_run_result_destroy(&dry, allocator)
	if !dry.effects.status.success {
		return {}, Operation_Error.Dry_Run_Failed
	}
	sig, sig_err := sui.sign_transaction(kp, tx_bytes, allocator)
	if sig_err != .None {
		return {}, sig_err
	}
	defer delete(sig, allocator)
	sigs := [1]string{sig}
	options := Transaction_Options{show_effects = true}
	return execute_transaction_block(
		c,
		tx_bytes,
		sigs[:],
		options,
		.Wait_For_Local_Execution,
		allocator,
	)
}

@(private, require_results)
is_not_found_message :: proc(message: string) -> bool {
	return strings.contains(message, "not found") ||
		strings.contains(message, "Not found") ||
		strings.contains(message, "Not Found") ||
		strings.contains(message, "does not exist")
}

// wait_for_transaction polls sui_getTransactionBlock until the transaction
// is available or timeout elapses. A "not found" RPC error is retried; any
// other error is returned immediately. poll is clamped to at least 1 ms.
@(require_results)
wait_for_transaction :: proc(
	c: ^Client,
	digest: string,
	timeout := 60 * time.Second,
	poll := time.Second,
	allocator := context.allocator,
) -> (Transaction_Block_Result, Error) {
	poll_interval := poll
	if poll_interval <= 0 {
		poll_interval = time.Millisecond
	}
	start := time.tick_now()
	options := Transaction_Options{show_effects = true}
	for {
		result, err := get_transaction_block(c, digest, options, allocator)
		if err == nil {
			return result, nil
		}
		retry := false
		switch e in err {
		case Rpc_Error:
			retry = is_not_found_message(e.message)
		case Transport_Error, Decode_Error, sui.Error, Operation_Error:
			retry = false
		}
		if !retry {
			return {}, err
		}
		error_destroy(&err, allocator)
		elapsed := time.tick_since(start)
		if elapsed >= timeout {
			return {}, Operation_Error.Wait_Timeout
		}
		remaining := timeout - elapsed
		sleep_for := poll_interval
		if sleep_for > remaining {
			sleep_for = remaining
		}
		if sleep_for > 0 {
			time.sleep(sleep_for)
		}
	}
}
