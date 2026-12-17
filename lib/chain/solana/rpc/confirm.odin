package sol_rpc

import "core:time"
import core "onaz:chain/solana/core"

@(private, require_results)
commitment_rank :: proc(c: Commitment) -> int {
	switch c {
	case .Processed:
		return 0
	case .Confirmed:
		return 1
	case .Finalized:
		return 2
	}
	return 2
}

@(private, require_results)
status_reaches_commitment :: proc(status: Signature_Status, target: Commitment) -> bool {
	level := Commitment.Finalized
	if confirmed, ok := status.confirmation_status.?; ok {
		level = confirmed
	} else if _, has_confirmations := status.confirmations.?; has_confirmations {
		level = .Confirmed
	}
	return commitment_rank(level) >= commitment_rank(target)
}

// confirm_transaction polls getSignatureStatuses until sig reaches commitment
// (or fails), sleeping poll between attempts up to timeout. It returns
// Confirm_Error.Timeout when the deadline expires and
// Confirm_Error.Transaction_Failed when the transaction status carries an err.
@(require_results)
confirm_transaction :: proc(
	c: ^Client,
	sig: core.Signature,
	commitment := DEFAULT_COMMITMENT,
	timeout := CONFIRM_TIMEOUT_DEFAULT,
	poll := CONFIRM_POLL_DEFAULT,
	allocator := context.allocator,
) -> Error {
	start := time.tick_now()
	sigs := [1]core.Signature{sig}
	for {
		result, err := get_signature_statuses(c, sigs[:], false, allocator)
		if err != nil {
			return err
		}
		done := false
		failed := false
		if len(result.value) > 0 {
			if status, has := result.value[0].?; has {
				_, has_err := status.err.?
				failed = has_err
				if !failed {
					done = status_reaches_commitment(status, commitment)
				}
			}
		}
		signature_statuses_result_destroy(&result, allocator)
		if failed {
			return Confirm_Error.Transaction_Failed
		}
		if done {
			return nil
		}
		elapsed := time.tick_diff(start, time.tick_now())
		if elapsed >= timeout {
			return Confirm_Error.Timeout
		}
		delay := poll
		remaining := timeout - elapsed
		if delay > remaining {
			delay = remaining
		}
		if delay > 0 {
			time.sleep(delay)
		}
	}
}

// send_and_confirm sends tx with send_transaction and waits for it to reach
// commitment.
@(require_results)
send_and_confirm :: proc(
	c: ^Client,
	tx: core.Transaction,
	options := Send_Transaction_Options{},
	commitment := DEFAULT_COMMITMENT,
	timeout := CONFIRM_TIMEOUT_DEFAULT,
	poll := CONFIRM_POLL_DEFAULT,
	allocator := context.allocator,
) -> (core.Signature, Error) {
	sig, err := send_transaction_tx(c, tx, options, allocator)
	if err != nil {
		return {}, err
	}
	if cerr := confirm_transaction(c, sig, commitment, timeout, poll, allocator); cerr != nil {
		return {}, cerr
	}
	return sig, nil
}
