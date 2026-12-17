// High-level struct marshaling, then the same Hedera-shaped message
// built and read with the low-level Encoder/Decoder procs. No input
// files are read.
package main

import "onaz:encoding/protobuf"

import "core:fmt"

Account_ID :: struct {
	shard: i64 `pb:"1"`,
	realm: i64 `pb:"2"`,
	num:   i64 `pb:"3"`,
}

Account_Amount :: struct {
	account_id: Account_ID `pb:"1"`,
	amount:     i64        `pb:"2,sint"`,
}

Crypto_Transfer :: struct {
	transfers: []Account_Amount `pb:"1"`,
}

print_hex :: proc(label: string, data: []u8) {
	fmt.printf("%s: ", label)
	for b in data {
		fmt.printf("%02x", b)
	}
	fmt.println()
}

main :: proc() {
	body := Crypto_Transfer{
		transfers = []Account_Amount{
			{account_id = Account_ID{num = 2}, amount = -100},
			{account_id = Account_ID{shard = 5, realm = 6, num = 7}, amount = 100},
		},
	}
	// High level: one call each way.
	high, herr := protobuf.marshal(body)
	defer delete(high)
	if herr != .None {
		fmt.printfln("marshal failed: %v", herr)
		return
	}
	print_hex("high", high)
	back: Crypto_Transfer
	if uerr := protobuf.unmarshal(high, &back); uerr != .None {
		fmt.printfln("unmarshal failed: %v", uerr)
		return
	}
	defer delete(back.transfers)
	fmt.printfln("high round-trip: %d transfers, first num=%d amount=%d",
		len(back.transfers), back.transfers[0].account_id.num, back.transfers[0].amount)
	// Low level: hand-built with reserve-and-backfill nested messages
	// and proto3 default omission (zero shard/realm are skipped).
	e: protobuf.Encoder
	if err := protobuf.encoder_init(&e, 64); err != .None {
		fmt.printfln("encoder_init failed: %v", err)
		return
	}
	defer protobuf.encoder_destroy(&e)
	for tr in body.transfers {
		outer_mark, berr := protobuf.message_begin(&e, 1)
		if berr != .None {
			fmt.printfln("message_begin failed: %v", berr)
			return
		}
		inner_mark, ierr := protobuf.message_begin(&e, 1)
		if ierr != .None {
			fmt.printfln("message_begin failed: %v", ierr)
			return
		}
		_ = protobuf.put_int64_field(&e, 1, tr.account_id.shard)
		_ = protobuf.put_int64_field(&e, 2, tr.account_id.realm)
		_ = protobuf.put_int64_field(&e, 3, tr.account_id.num)
		_ = protobuf.message_end(&e, inner_mark)
		_ = protobuf.put_sint64_field(&e, 2, tr.amount)
		_ = protobuf.message_end(&e, outer_mark)
	}
	print_hex("low ", protobuf.encoder_bytes(&e))
	// Low-level decode: iterate tags, descend into sub-decoders.
	d := protobuf.decoder_init(protobuf.encoder_bytes(&e))
	for !protobuf.decoder_is_empty(&d) {
		field, _, ok, nerr := protobuf.next_field(&d)
		if nerr != .None || !ok {
			fmt.printfln("next_field failed: %v", nerr)
			return
		}
		if field != 1 {
			_ = protobuf.skip(&d)
			continue
		}
		sub, serr := protobuf.sub_decoder(&d)
		if serr != .None {
			fmt.printfln("sub_decoder failed: %v", serr)
			return
		}
		for !protobuf.decoder_is_empty(&sub) {
			ifield, _, iok, ierr2 := protobuf.next_field(&sub)
			if ierr2 != .None || !iok {
				fmt.printfln("next_field failed: %v", ierr2)
				return
			}
			if ifield == 1 {
				id_sub, id_err := protobuf.sub_decoder(&sub)
				if id_err != .None {
					fmt.printfln("sub_decoder failed: %v", id_err)
					return
				}
				for !protobuf.decoder_is_empty(&id_sub) {
					_, _, _, aerr := protobuf.next_field(&id_sub)
					if aerr != .None {
						fmt.printfln("next_field failed: %v", aerr)
						return
					}
					_ = protobuf.skip(&id_sub)
				}
			} else {
				amt, aerr := protobuf.get_sint64(&sub)
				if aerr != .None {
					fmt.printfln("get_sint64 failed: %v", aerr)
					return
				}
				fmt.printfln("low amount: %d", amt)
			}
		}
	}
}
