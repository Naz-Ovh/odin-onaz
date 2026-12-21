#+build js
package main

import wallet_browser "onaz:chain/wallet/browser"

storage_event :: proc(user: rawptr, event: wallet_browser.Wallet_Storage_Event) {
	s := (^Sample)(user)
	if s == nil || s.done {
		return
	}
	switch s.step {
	case .InitialLoad:
		// A missing record after restart must never start another transfer.
		if event.status == .NotFound && s.session_token == FIRST_SESSION {
			phase1_initial_load_not_found(s, event)
			return
		}
		if event.status == .Ok && s.session_token == RESTORE_SESSION {
			phase2_initial_load_ok(s, event)
			return
		}
		fail(s, .InitialLoadEvent)
	case .Phase1StorageSave:
		phase1_storage_save_event(s, event)
	case .Phase2StaleConflict:
		phase2_stale_conflict_event(s, event)
	case .Phase2PostConflictLoad:
		phase2_post_conflict_load_event(s, event)
	case .Phase2Tombstone:
		phase2_tombstone_event(s, event)
	case .Phase2VerifyLoad:
		phase2_verify_load_event(s, event)
	case .Phase2StaleTombstone:
		phase2_stale_tombstone_event(s, event)
	case .Phase1Running, .Phase2ChainCheck, .Phase2ReceiptWait, .Idle:
		fail(s, .UnexpectedStorageEvent)
	}
}
