package sui_rpc

import "core:strings"
import "core:testing"
import sui "onaz:chain/sui/core"

@(test)
test_strict_number_parsing :: proc(t: ^testing.T) {
	max64, err := parse_u64_string("18446744073709551615")
	testing.expect(t, err == nil && max64 == max(u64))
	zero, zerr := parse_u64_string("0")
	testing.expect(t, zerr == nil && zero == 0)
	bad_u64 := []string{"", "-1", "+1", "01", "1 ", " 1", "1.0", "0x10", "abc"}
	for s in bad_u64 {
		_, berr := parse_u64_string(s)
		testing.expect_value(t, berr, Decode_Error.Invalid_Number)
	}
	_, over := parse_u64_string("18446744073709551616")
	testing.expect_value(t, over, Decode_Error.Overflow)

	max128, uerr := parse_u128_string("340282366920938463463374607431768211455")
	testing.expect(t, uerr == nil && max128 == max(u128))
	_, uover := parse_u128_string("340282366920938463463374607431768211456")
	testing.expect_value(t, uover, Decode_Error.Overflow)

	max_i, ierr := parse_i128_string("170141183460469231731687303715884105727")
	testing.expect(t, ierr == nil && max_i == max(i128))
	min_i, min_err := parse_i128_string("-170141183460469231731687303715884105728")
	testing.expect(t, min_err == nil && min_i == min(i128))
	neg, nerr := parse_i128_string("-1010")
	testing.expect(t, nerr == nil && neg == -1010)
	_, iover := parse_i128_string("170141183460469231731687303715884105728")
	testing.expect_value(t, iover, Decode_Error.Overflow)
	_, iminover := parse_i128_string("-170141183460469231731687303715884105729")
	testing.expect_value(t, iminover, Decode_Error.Overflow)
	bad_i := []string{"", "-", "+1", "01", "1x"}
	for s in bad_i {
		_, berr := parse_i128_string(s)
		testing.expect_value(t, berr, Decode_Error.Invalid_Number)
	}
}

@(test)
test_address_digest_and_base64_parsing :: proc(t: ^testing.T) {
	addr, err := parse_address("0x1")
	testing.expect(t, err == nil && addr == test_addr("0x1"))
	_, bad_addr := parse_address("0xzz")
	testing.expect_value(t, bad_addr, Decode_Error.Invalid_Address)

	digest, derr := parse_object_digest("nFAotWMwqNMVCc6ZGHgykjcymYEmX14brjNwm5zng8K")
	testing.expect(t, derr == nil)
	expected_addr, _ := sui.address_from_hex("0b97285023348f93a856a1714a259d0e436ac55a26c34b5f70badd373360813c")
	testing.expect(t, sui.object_digest_bytes(digest) == sui.address_bytes(expected_addr))
	_, bad_digest := parse_object_digest("0OIl")
	testing.expect_value(t, bad_digest, Decode_Error.Invalid_Digest)

	bytes, b64err := parse_base64_bytes("AQID")
	testing.expect(t, b64err == nil && len(bytes) == 3 && bytes[0] == 1 && bytes[2] == 3)
	delete(bytes)
	_, bad_b64 := parse_base64_bytes("AQI")
	testing.expect_value(t, bad_b64, Decode_Error.Invalid_Base64)
	_, bad_b64_chars := parse_base64_bytes("!!!!")
	testing.expect_value(t, bad_b64_chars, Decode_Error.Invalid_Base64)
}

@(test)
test_low_level_request_builder_and_response :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	request_begin(&b, 9, "suix_queryEvents")
	filter := Event_Filter_All{}
	param_event_filter(&b, filter)
	param_event_id(&b, Event_Id{
		tx_digest = "FFwCMgC7FHBLEwfL9JeSeR2EhMAZMykUPVW1kE3HgTMe",
		event_seq = 1,
	})
	param_uint(&b, 100)
	param_bool(&b, true)
	request_end(&b)
	want := `{"jsonrpc":"2.0","id":9,"method":"suix_queryEvents","params":[{"All":[]},{"txDigest":"FFwCMgC7FHBLEwfL9JeSeR2EhMAZMykUPVW1kE3HgTMe","eventSeq":"1"},100,true]}`
	testing.expect_value(t, strings.to_string(b), want)

	raw := `{"jsonrpc":"2.0","id":1,"error":{"code":-32602,"message":"Invalid params","data":"bad"}}`
	resp, rerr := parse_response(raw)
	testing.expect(t, rerr == nil)
	rpc_err, has := resp.error.?
	testing.expect(t, has && rpc_err.code == -32602)
	testing.expect_value(t, rpc_err.message, "Invalid params")
	rpc_response_destroy(&resp)
}
