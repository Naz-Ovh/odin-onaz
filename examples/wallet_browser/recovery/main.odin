#+build js
package main

import "base:runtime"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import types "onaz:chain/evm/types"
import wallet_browser "onaz:chain/wallet/browser"

foreign import sample_lib "recovery_sample"

foreign sample_lib {
	sample_config_url :: proc "contextless" (kind: i32, ptr: rawptr, cap: i32) -> i32 ---
	sample_session_token :: proc "contextless" () -> u64 ---
	sample_signal_done :: proc "contextless" (
		ok: i32,
		phase: i32,
		completed: i32,
		failed: i32,
		error_code: i32,
	) ---
}

KEY_HEX :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
RECIPIENT_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
EXPECTED_HASH_HEX :: "0xebb6cdb3083d24c0ff2779d888ed12e7ca9bf6a8c8a8d5c80f5e2127c19cdcbe"
EXPECTED_RECEIPT_BLOCK_HASH_HEX :: "0x2222222222222222222222222222222222222222222222222222222222222222"
EXPECTED_RECEIPT_BLOCK_NUMBER :: u64(16)
ORIGIN :: "https://onaz-recovery.fixture"
DB_NAME :: "onaz-tx-recovery-fixture"
SLOT_PENDING :: "pending.tx"
CHAIN_ID :: u64(31337)
NONCE :: u64(42)
MAX_RPC_RESPONSE_BYTES :: u64(64 * 1024)
FIRST_SESSION :: u64(0x100000000001)
RESTORE_SESSION :: u64(0x200000000002)

Check_Id :: enum i32 {
	None = 0,
	ConfigUrl,
	SignerInit,
	PermissionsInit,
	Grant,
	ClientInit,
	RecoveryInit,
	FetchInit,
	StorageInit,
	InitialLoadStart,
	InitialLoadEvent,
	TxStart,
	TxActionError,
	TxRecoveryReply,
	PrepareEvent,
	PrepareHash,
	PrepareSaveStart,
	SaveRegister,
	StorageSaveEvent,
	BadCommitAccepted,
	ArmCorrect,
	ArmAction,
	DispatchBeforeCommit,
	Phase2ChainStart,
	Phase2ChainEvent,
	Phase2ChainValue,
	Phase2Unknown,
	Phase2UnknownFields,
	Phase2StaleStart,
	Phase2StaleEvent,
	Phase2VerifyConflictLoad,
	Phase2WrongCleanup,
	Phase2ReceiptStart,
	Phase2ReceiptEvent,
	Phase2ReceiptDecode,
	Phase2ReceiptMissing,
	Phase2ReceiptHash,
	Phase2ReceiptIdentity,
	Phase2Cleanup,
	Phase2CleanupFields,
	Phase2TombstoneStart,
	Phase2TombstoneEvent,
	Phase2VerifyTombstoneLoad,
	Phase2EmptyRecordAccepted,
	Phase2StaleTombstoneStart,
	Phase2StaleTombstoneEvent,
	UnexpectedStorageEvent,
	UnexpectedFetchEvent,
	Phase2ActionAttempt,
	UnsupportedAction,
	OutOfMemory,
}

Step :: enum u8 {
	Idle,
	InitialLoad,
	Phase1Running,
	Phase1StorageSave,
	Phase2ChainCheck,
	Phase2StaleConflict,
	Phase2PostConflictLoad,
	Phase2ReceiptWait,
	Phase2Tombstone,
	Phase2VerifyLoad,
	Phase2StaleTombstone,
}

Receipt_Params :: struct {
	hash: types.Hash,
}

Sample :: struct {
	allocator:                   runtime.Allocator,
	phase:                       i32,
	step:                        Step,
	completed:                   int,
	failed:                      int,
	error_code:                  int,
	done:                        bool,
	fetch:                       browser.Fetch_Adapter,
	storage:                     wallet_browser.Wallet_Storage,
	evm_client:                  client.Client,
	has_client:                  bool,
	permissions:                 client.Origin_Permissions,
	has_permissions:             bool,
	caller:                      client.Wallet_Caller,
	tx:                          client.Async_Tx_State,
	recovery:                    client.Async_Tx_Recovery_State,
	has_recovery:                bool,
	sender:                      types.Address,
	recipient:                   types.Address,
	expected_hash:               types.Hash,
	expected_receipt_block_hash: types.Hash,
	attempt_hash:                types.Hash,
	record_buf:                  [client.ASYNC_TX_ATTEMPT_MAX_BYTES]u8,
	record_len:                  int,
	origin_buf:                  [client.ASYNC_TX_ATTEMPT_MAX_ORIGIN]u8,
	session_token:               u64,
	prepare_generation:          u64,
	save_op_id:                  u64,
	tx_request_id:               u64,
	chain_request_id:            u64,
	tx_active:                   bool,
	armed:                       bool,
	receipt_request_id:          u64,
	receipt_params:              Receipt_Params,
}

sample_state: Sample

main :: proc() {
	sample_state = Sample{allocator = context.allocator}
	s := &sample_state
	if !init_state(s) {
		return
	}
	url_buf: [512]u8
	url_len := sample_config_url(0, raw_data(url_buf[:]), i32(len(url_buf)))
	if url_len <= 0 || int(url_len) > len(url_buf) {
		fail(s, .ConfigUrl)
		return
	}
	fetch_options := browser.Adapter_Options{
		capacity           = 1,
		max_response_bytes = MAX_RPC_RESPONSE_BYTES,
		user               = s,
		on_event           = tx_fetch_event,
	}
	fetch, ferr := browser.fetch_adapter_init(
		string(url_buf[:int(url_len)]),
		fetch_options,
		s.allocator,
	)
	if ferr != nil {
		destroy_rpc_error(ferr, s.allocator)
		fail(s, .FetchInit)
		return
	}
	s.fetch = fetch
	ok_check(s)

	storage_options := wallet_browser.Wallet_Storage_Options{
		max_bytes = client.ASYNC_TX_ATTEMPT_MAX_BYTES,
		database = DB_NAME,
		slot     = SLOT_PENDING,
		user     = s,
		on_event = storage_event,
	}
	storage, serr := wallet_browser.wallet_storage_init(storage_options, s.allocator)
	if serr != .Ok {
		fail(s, .StorageInit)
		return
	}
	s.storage = storage
	ok_check(s)
	_, lstatus := wallet_browser.wallet_storage_load(&s.storage)
	if lstatus != .Ok {
		fail(s, .InitialLoadStart)
		return
	}
	s.step = .InitialLoad
}
