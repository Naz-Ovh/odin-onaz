package sol_rpc

import "core:encoding/base64"
import "core:strings"
import core "onaz:chain/solana/core"
import "onaz:net/jsonrpc"

write_json_string :: jsonrpc.write_json_string
write_param_sep :: jsonrpc.write_param_sep
write_object_key :: jsonrpc.write_object_key
request_begin :: jsonrpc.request_begin
request_end :: jsonrpc.request_end
batch_begin :: jsonrpc.batch_begin
batch_end :: jsonrpc.batch_end
param_raw :: jsonrpc.param_raw
param_null :: jsonrpc.param_null
param_bool :: jsonrpc.param_bool
param_string :: jsonrpc.param_string
param_int :: jsonrpc.param_int
param_uint :: jsonrpc.param_uint
param_array_begin :: jsonrpc.param_array_begin
param_array_end :: jsonrpc.param_array_end
param_object_begin :: jsonrpc.param_object_begin
param_object_end :: jsonrpc.param_object_end

// commitment_to_string returns the JSON-RPC name of c.
commitment_to_string :: proc(c: Commitment) -> string {
	switch c {
	case .Processed:
		return "processed"
	case .Confirmed:
		return "confirmed"
	case .Finalized:
		return "finalized"
	}
	return "finalized"
}

// transaction_encoding_to_string returns the JSON-RPC encoding name.
transaction_encoding_to_string :: proc(encoding: Transaction_Encoding) -> string {
	switch encoding {
	case .Json:
		return "json"
	case .Base64:
		return "base64"
	}
	return "json"
}

// param_pubkey writes a 32-byte public key as a JSON string.
param_pubkey :: proc(b: ^strings.Builder, p: core.Pubkey) {
	write_param_sep(b)
	buf: [core.PUBKEY_BASE58_MAX]u8
	s := core.pubkey_to_string_buf(p, &buf)
	strings.write_byte(b, '"')
	strings.write_string(b, s)
	strings.write_byte(b, '"')
}

// param_hash writes a 32-byte hash as a Base58 JSON string.
param_hash :: proc(b: ^strings.Builder, h: core.Hash) {
	write_param_sep(b)
	buf: [core.PUBKEY_BASE58_MAX]u8
	s := core.hash_to_string_buf(h, &buf)
	strings.write_byte(b, '"')
	strings.write_string(b, s)
	strings.write_byte(b, '"')
}

// param_signature writes a 64-byte signature as a Base58 JSON string.
param_signature :: proc(b: ^strings.Builder, sig: core.Signature) {
	write_param_sep(b)
	buf: [core.SIGNATURE_BASE58_MAX]u8
	s := core.signature_to_string_buf(sig, &buf)
	strings.write_byte(b, '"')
	strings.write_string(b, s)
	strings.write_byte(b, '"')
}

// param_commitment writes the commitment as a JSON string.
param_commitment :: proc(b: ^strings.Builder, commitment: Commitment) {
	param_string(b, commitment_to_string(commitment))
}

// param_base64_bytes writes bytes as a standard padded Base64 JSON string.
param_base64_bytes :: proc(b: ^strings.Builder, data: []u8) {
	write_param_sep(b)
	strings.write_byte(b, '"')
	buf: [1024]u8
	rest := data
	for len(rest) > 0 {
		n := min(len(rest), 768)
		chunk := rest[:n]
		encoded, err := base64.encode_into_buf(buf[:], chunk, base64.ENC_TABLE)
		if err == nil {
			strings.write_bytes(b, encoded)
		}
		rest = rest[n:]
	}
	strings.write_byte(b, '"')
}

// param_pubkeys writes an array of public keys as one JSON parameter.
param_pubkeys :: proc(b: ^strings.Builder, keys: []core.Pubkey) {
	write_param_sep(b)
	strings.write_byte(b, '[')
	for key, i in keys {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		buf: [core.PUBKEY_BASE58_MAX]u8
		s := core.pubkey_to_string_buf(key, &buf)
		strings.write_byte(b, '"')
		strings.write_string(b, s)
		strings.write_byte(b, '"')
	}
	strings.write_byte(b, ']')
}

// param_signatures writes an array of signatures as one JSON parameter.
param_signatures :: proc(b: ^strings.Builder, sigs: []core.Signature) {
	write_param_sep(b)
	strings.write_byte(b, '[')
	for sig, i in sigs {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		buf: [core.SIGNATURE_BASE58_MAX]u8
		s := core.signature_to_string_buf(sig, &buf)
		strings.write_byte(b, '"')
		strings.write_string(b, s)
		strings.write_byte(b, '"')
	}
	strings.write_byte(b, ']')
}

// param_commitment_config writes {"commitment":"..."} as the next param.
param_commitment_config :: proc(b: ^strings.Builder, commitment: Commitment) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "commitment")
	param_string(b, commitment_to_string(commitment))
	strings.write_byte(b, '}')
}

// param_account_config writes the getAccountInfo/getMultipleAccounts config
// requesting base64 data encoding.
param_account_config :: proc(b: ^strings.Builder, commitment: Commitment) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "encoding")
	param_string(b, "base64")
	write_object_key(b, "commitment")
	param_string(b, commitment_to_string(commitment))
	strings.write_byte(b, '}')
}

// param_token_accounts_config writes the getTokenAccountsByOwner config
// requesting jsonParsed account data.
param_token_accounts_config :: proc(b: ^strings.Builder, commitment: Commitment) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "encoding")
	param_string(b, "jsonParsed")
	write_object_key(b, "commitment")
	param_string(b, commitment_to_string(commitment))
	strings.write_byte(b, '}')
}

// param_signature_statuses_config writes the getSignatureStatuses config.
param_signature_statuses_config :: proc(b: ^strings.Builder, search_transaction_history: bool) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "searchTransactionHistory")
	param_bool(b, search_transaction_history)
	strings.write_byte(b, '}')
}

// param_get_transaction_config writes the getTransaction config object.
param_get_transaction_config :: proc(
	b: ^strings.Builder,
	encoding: Transaction_Encoding,
	commitment: Commitment,
	max_supported_transaction_version: Maybe(u64) = nil,
) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "encoding")
	param_string(b, transaction_encoding_to_string(encoding))
	write_object_key(b, "commitment")
	param_string(b, commitment_to_string(commitment))
	if version, ok := max_supported_transaction_version.?; ok {
		write_object_key(b, "maxSupportedTransactionVersion")
		param_uint(b, version)
	}
	strings.write_byte(b, '}')
}

// param_send_transaction_config writes the sendTransaction config object.
// encoding is always "base64"; unset Maybe options are omitted.
param_send_transaction_config :: proc(b: ^strings.Builder, options: Send_Transaction_Options) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "encoding")
	param_string(b, "base64")
	if skip, ok := options.skip_preflight.?; ok {
		write_object_key(b, "skipPreflight")
		param_bool(b, skip)
	}
	if commitment, ok := options.preflight_commitment.?; ok {
		write_object_key(b, "preflightCommitment")
		param_string(b, commitment_to_string(commitment))
	}
	if retries, ok := options.max_retries.?; ok {
		write_object_key(b, "maxRetries")
		param_uint(b, retries)
	}
	strings.write_byte(b, '}')
}

// param_simulate_transaction_config writes the simulateTransaction config.
param_simulate_transaction_config :: proc(
	b: ^strings.Builder,
	commitment: Commitment,
	options: Simulate_Transaction_Options,
) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	write_object_key(b, "encoding")
	param_string(b, "base64")
	write_object_key(b, "commitment")
	param_string(b, commitment_to_string(commitment))
	if verify, ok := options.sig_verify.?; ok {
		write_object_key(b, "sigVerify")
		param_bool(b, verify)
	}
	if replace, ok := options.replace_recent_blockhash.?; ok {
		write_object_key(b, "replaceRecentBlockhash")
		param_bool(b, replace)
	}
	strings.write_byte(b, '}')
}

// param_token_account_filter writes {"mint":...} or {"programId":...}.
// Exactly one filter field should be set.
param_token_account_filter :: proc(b: ^strings.Builder, filter: Token_Account_Filter) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	if mint, ok := filter.mint.?; ok {
		write_object_key(b, "mint")
		param_pubkey(b, mint)
	} else if program_id, program_ok := filter.program_id.?; program_ok {
		write_object_key(b, "programId")
		param_pubkey(b, program_id)
	}
	strings.write_byte(b, '}')
}

// param_logs_filter writes "all" or {"mentions":[...]} for logsSubscribe.
param_logs_filter :: proc(b: ^strings.Builder, filter: Logs_Filter) {
	switch filter.kind {
	case .All:
		param_string(b, "all")
	case .Mentions:
		write_param_sep(b)
		strings.write_byte(b, '{')
		write_object_key(b, "mentions")
		param_pubkeys(b, filter.mentions)
		strings.write_byte(b, '}')
	}
}

// param_rent_exemption_length writes the data length for
// getMinimumBalanceForRentExemption.
param_rent_exemption_length :: proc(b: ^strings.Builder, data_len: u64) {
	param_uint(b, data_len)
}
