package main

import "onaz:encoding/bcs"

import "core:fmt"

Payment :: struct {
	urgent: bool,
	amount: u64,
	memo:   string,
	parent: Maybe(u64),
}

print_hex :: proc(label: string, data: []u8) {
	fmt.print(label)
	for b in data {
		fmt.printf("%02x", b)
	}
	fmt.println()
}

main :: proc() {
	value := Payment{
		urgent = true,
		amount = 0x1234,
		memo   = "sui",
		parent = u64(7),
	}

	// High level: one call encodes and one decodes the whole value.
	encoded, err := bcs.marshal(value)
	if err != .None {
		fmt.printfln("marshal failed: %v", err)
		return
	}
	defer delete(encoded)
	print_hex("high bytes: ", encoded)

	decoded: Payment
	err = bcs.unmarshal(encoded, &decoded)
	if err != .None {
		fmt.printfln("unmarshal failed: %v", err)
		return
	}
	defer delete(decoded.memo)
	parent, has_parent := decoded.parent.?
	fmt.printfln("high value: urgent=%v amount=%d memo=%s parent=%d/%v", decoded.urgent, decoded.amount, decoded.memo, parent, has_parent)

	// Low level: the same layout built and read with Encoder / Decoder.
	e: bcs.Encoder
	if ierr := bcs.encoder_init(&e); ierr != .None {
		fmt.printfln("encoder_init failed: %v", ierr)
		return
	}
	defer bcs.encoder_destroy(&e)
	_ = bcs.put_bool(&e, true)
	_ = bcs.put_u64(&e, 0x1234)
	_ = bcs.put_string(&e, "sui")
	_ = bcs.put_option_tag(&e, true)
	_ = bcs.put_u64(&e, 7)
	low_bytes := bcs.encoder_bytes(&e)
	print_hex("low bytes:  ", low_bytes)

	d := bcs.decoder_init(encoded)
	urgent, _ := bcs.get_bool(&d)
	amount, _ := bcs.get_u64(&d)
	memo, _ := bcs.get_string(&d)
	has_parent_low, _ := bcs.get_option_tag(&d)
	pvalue, _ := bcs.get_u64(&d)
	fmt.printfln("low value:  urgent=%v amount=%d memo=%s parent=%d/%v", urgent, amount, memo, pvalue, has_parent_low)
	fmt.printfln("same bytes: %v", string(low_bytes) == string(encoded))
	fmt.printfln("finished:   %v", bcs.finish(&d) == .None)
}
