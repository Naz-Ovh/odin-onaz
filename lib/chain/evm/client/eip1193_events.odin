// Caller-driven, opt-in wallet event subscriptions for one exact origin.
//
// A subscription borrows its origin string unchanged for its lifetime and
// owns no heap/list; create it with wallet_events_subscribe. Each call
// returns at most one event and a bool: false means deduplicated/no change.
// The host drives connection, account and chain events explicitly:
//
//	sub, err := wallet_events_subscribe("https://app.example")
//	ev, sent, connect_err := wallet_events_connect(&sub, &c, observed_chain)
//	ev, sent, err = wallet_events_sync_accounts(&sub, &c, &permissions)
//	ev, sent, err = wallet_events_sync_chain(&sub, &c, observed_chain)
//	ev, sent, err = wallet_events_disconnect(&sub)
//
// Trust boundary: no provider payload is ingested and event code performs no
// RPC or allocation. The host must pass host_verified_chain_id only after a
// live verification (for example rpc.chain_id) succeeded; event code rejects
// it unless it equals Client.chain_id (nil/mismatch/zero is Invalid_Params).
// Accounts come only from the client signer when the exact origin grant
// matches it; provider accountsChanged/chainChanged cannot grant or expose.
// Account discovery stays separate via eth_accounts/eth_requestAccounts.
// Disconnect clears cached account/chain state so reconnect never replays
// stale accounts. Events are values: account present means [signer], absent
// means the empty accounts list; origin is borrowed from the subscription.
package client

import types "onaz:chain/evm/types"

// Wallet_Event_Kind identifies one wallet-side event delivered to an origin.
Wallet_Event_Kind :: enum u8 {
	Connect,
	Disconnect,
	Accounts_Changed,
	Chain_Changed,
}

// Wallet_Event is a caller-owned value result. origin borrows the
// subscription's stable origin. chain_id is set for Connect/Chain_Changed;
// account is set only for Accounts_Changed with one verified visible account
// and is nil for the empty accounts list.
Wallet_Event :: struct {
	kind:     Wallet_Event_Kind,
	origin:   string,
	chain_id: Maybe(u64),
	account:  Maybe(types.Address),
}

// Wallet_Event_Subscription is one caller-owned subscription for one exact
// origin. origin is borrowed and must stay alive and unchanged until the
// subscription is discarded. Zero value is inert and rejected by procs.
Wallet_Event_Subscription :: struct {
	origin:      string,
	connected:   bool,
	has_account: bool,
	account:     types.Address,
	chain_id:    u64,
}

@(private, require_results)
wallet_events_subscription_valid :: proc(sub: ^Wallet_Event_Subscription) -> bool {
	return sub != nil && origin_is_valid(sub.origin)
}

@(private, require_results)
wallet_events_verified_chain :: proc(c: ^Client, observed_chain_id: u64) -> (u64, bool) {
	if c == nil || observed_chain_id == 0 {
		return 0, false
	}
	committed, ok := c.chain_id.?
	if !ok || committed != observed_chain_id {
		return 0, false
	}
	return committed, true
}

@(private, require_results)
wallet_events_visible_account :: proc(
	c: ^Client,
	permissions: ^Origin_Permissions,
	origin: string,
) -> (types.Address, bool) {
	addr, has_signer := client_signer_address(c)
	if !has_signer {
		return {}, false
	}
	granted, has_grant := origin_permissions_lookup(permissions, origin)
	if !has_grant || granted != addr {
		return {}, false
	}
	return addr, true
}

// wallet_events_subscribe creates an inert per-origin subscription borrowing
// origin. Invalid/empty origins return Invalid_Params and no subscription
// state; no allocation or discovery occurs.
@(require_results)
wallet_events_subscribe :: proc(origin: string) -> (Wallet_Event_Subscription, Error) {
	if !origin_is_valid(origin) {
		return {}, Error(Client_Error.Invalid_Params)
	}
	return Wallet_Event_Subscription{origin = origin}, nil
}

// wallet_events_connect emits Connect once for a disconnected subscription.
// observed_chain_id must equal the committed Client.chain_id; it does not
// query RPC or discover accounts. Duplicate connect returns emitted=false.
@(require_results)
wallet_events_connect :: proc(
	sub: ^Wallet_Event_Subscription,
	c: ^Client,
	host_verified_chain_id: u64,
) -> (event: Wallet_Event, emitted: bool, err: Error) {
	if !wallet_events_subscription_valid(sub) {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if c == nil {
		return event, false, Error(Client_Error.Null_Client)
	}
	chain, chain_ok := wallet_events_verified_chain(c, host_verified_chain_id)
	if !chain_ok {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if sub.connected {
		return event, false, nil
	}
	sub.connected = true
	sub.has_account = false
	sub.account = {}
	sub.chain_id = chain
	event = Wallet_Event{
		kind     = .Connect,
		origin   = sub.origin,
		chain_id = chain,
	}
	return event, true, nil
}

// wallet_events_sync_accounts derives the exact origin's visible account from
// the client signer and permissions grant, emitting Accounts_Changed only on
// change. Revocation or signer mismatch emits an empty account list once and
// clears cached state; other origins' grants are never visible.
@(require_results)
wallet_events_sync_accounts :: proc(
	sub: ^Wallet_Event_Subscription,
	c: ^Client,
	permissions: ^Origin_Permissions,
) -> (event: Wallet_Event, emitted: bool, err: Error) {
	if !wallet_events_subscription_valid(sub) {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if !sub.connected {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if c == nil {
		return event, false, Error(Client_Error.Null_Client)
	}
	if permissions == nil {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	visible, has_visible := wallet_events_visible_account(c, permissions, sub.origin)
	if sub.has_account == has_visible && (!has_visible || sub.account == visible) {
		return event, false, nil
	}
	sub.has_account = has_visible
	if has_visible {
		sub.account = visible
	} else {
		sub.account = {}
	}
	event = Wallet_Event{
		kind   = .Accounts_Changed,
		origin = sub.origin,
	}
	if has_visible {
		event.account = visible
	}
	return event, true, nil
}

// wallet_events_sync_chain emits Chain_Changed only when the verified
// observation equals committed Client.chain_id and differs from the last
// published chain. It performs no RPC and rejects mismatched observations
// without changing state; write the resulting chain only through verified
// client paths before calling this.
@(require_results)
wallet_events_sync_chain :: proc(
	sub: ^Wallet_Event_Subscription,
	c: ^Client,
	host_verified_chain_id: u64,
) -> (event: Wallet_Event, emitted: bool, err: Error) {
	if !wallet_events_subscription_valid(sub) {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if !sub.connected {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if c == nil {
		return event, false, Error(Client_Error.Null_Client)
	}
	chain, chain_ok := wallet_events_verified_chain(c, host_verified_chain_id)
	if !chain_ok {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if sub.chain_id == chain {
		return event, false, nil
	}
	sub.chain_id = chain
	event = Wallet_Event{
		kind     = .Chain_Changed,
		origin   = sub.origin,
		chain_id = chain,
	}
	return event, true, nil
}

// wallet_events_disconnect emits Disconnect once for a connected subscription
// and clears cached account/chain visibility so a later reconnect starts
// fresh. It never emits for duplicate disconnects.
@(require_results)
wallet_events_disconnect :: proc(
	sub: ^Wallet_Event_Subscription,
) -> (event: Wallet_Event, emitted: bool, err: Error) {
	if !wallet_events_subscription_valid(sub) {
		return event, false, Error(Client_Error.Invalid_Params)
	}
	if !sub.connected {
		return event, false, nil
	}
	sub.connected = false
	sub.has_account = false
	sub.account = {}
	sub.chain_id = 0
	event = Wallet_Event{
		kind   = .Disconnect,
		origin = sub.origin,
	}
	return event, true, nil
}
