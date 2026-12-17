// High-level mirror calls over the mock transport, then the same
// account read through the low-level path/query/transport/decode
// procs. No network or files are used; the JSON is recorded-style
// testnet data with long arrays trimmed.
package main

import "core:fmt"
import mirror "onaz:chain/hedera/mirror"

ACCOUNT_JSON :: `{"account":"0.0.2","alias":null,"auto_renew_period":105825166,"balance":{"balance":3384347739420820540,"timestamp":"1797282537.538204132","tokens":[]},"created_timestamp":"1706812520.644859498","decline_reward":false,"deleted":false,"ethereum_nonce":0,"evm_address":"0x0000000000000000000000000000000000000002","expiry_timestamp":"1812637686.644859498","key":{"_type":"ED25519","key":"e06b22e0966108fa5d63fc6ae53f9824319b891cd4d6050dbf2b242be7e13344"},"memo":"","receiver_sig_required":false,"transactions":[],"links":{"next":null}}`
EXCHANGE_JSON :: `{"current_rate":{"cent_equivalent":139086,"expiration_time":1797285600,"hbar_equivalent":30000},"next_rate":{"cent_equivalent":138005,"expiration_time":1797289200,"hbar_equivalent":30000},"timestamp":"1797282061.427137732"}`
CONTRACT_RESULT_JSON :: `{"result":"0x0000000000005710"}`

main :: proc() {
	mock := mirror.Mock_Transport{
		entries = []mirror.Mock_Entry{
			{method = "GET", path = "/api/v1/accounts/0.0.2", response = ACCOUNT_JSON},
			{method = "GET", path = "/api/v1/network/exchangerate", response = EXCHANGE_JSON},
			{
				method = "POST",
				path = "/api/v1/contracts/call",
				request_body = `{"to":"0x0000000000000000000000000000000000000002","data":"0x47f1aae7","estimate":false}`,
				response = CONTRACT_RESULT_JSON,
			},
		},
	}
	// Live alternative: c := mirror.http_client_init(mirror.TESTNET_BASE_URL)
	c := mirror.client_init(mock)
	defer mirror.client_destroy(&c)

	// High-level: one call per endpoint.
	info, err := mirror.account_info(&c, "0.0.2")
	if err != nil {
		fmt.eprintln("account_info failed")
		return
	}
	defer mirror.account_info_destroy(&info)
	fmt.printfln("account 0.0.%d balance %d tinybars", info.account.num, info.balance)
	if arp, ok := info.auto_renew_period.?; ok {
		fmt.printfln("auto-renew period: %d", arp)
	}

	rates, rerr := mirror.exchange_rate(&c)
	if rerr != nil {
		fmt.eprintln("exchange_rate failed")
		return
	}
	fmt.printfln("rate: %d cents per %d hbar-equivalent units", rates.current_rate.cent_equivalent, rates.current_rate.hbar_equivalent)

	to: [20]u8
	to[19] = 2
	result, cerr := mirror.contract_call(&c, to, []u8{0x47, 0xf1, 0xaa, 0xe7})
	if cerr != nil {
		fmt.eprintln("contract_call failed")
		return
	}
	defer delete(result)
	fmt.printfln("contract_call result: %x", result)

	// Low-level: build the path, send through the transport, decode.
	path, perr := mirror.account_info_path("0.0.2")
	if perr != nil {
		fmt.eprintln("account_info_path failed")
		return
	}
	defer delete(path)
	resp, terr := mirror.transport_send(c.transport, .GET, path, nil)
	if terr != nil {
		fmt.eprintln("transport_send failed")
		return
	}
	defer delete(resp.body)
	decoded, derr := mirror.decode_account_info(string(resp.body))
	if derr != nil {
		fmt.eprintln("decode_account_info failed")
		return
	}
	fmt.printfln("low-level balance matches: %v", decoded.balance == info.balance)
	mirror.account_info_destroy(&decoded)

	// Strict parsers used for request/response fields.
	ts, ts_err := mirror.timestamp_parse("1234567890.123456789")
	if ts_err == nil {
		fmt.printfln("timestamp: %d sec %d nanos", ts.seconds, ts.nanos)
	}
	tid, tid_err := mirror.transaction_id_parse("0.0.8-1234567890-000000006")
	if tid_err == nil {
		text, ferr := mirror.transaction_id_format(tid)
		if ferr == nil {
			defer delete(text)
			fmt.printfln("tx id round-trip: %s", text)
		}
	}
}
