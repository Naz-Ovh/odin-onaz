// RFC 1035 / 3596 / 6891 DNS wire codec: query construction, response
// header/question/answer parsing, compression-safe name decoding.
package dns

import "core:crypto"
import "core:net"

read_u16 :: proc(p: []u8, off: int) -> u16 {
	return (u16(p[off]) << 8) | u16(p[off + 1])
}

write_u16 :: proc(p: []u8, off: int, v: u16) {
	p[off] = u8(v >> 8)
	p[off + 1] = u8(v)
}

// random_transaction_id returns a cryptographically random 16-bit DNS ID.
random_transaction_id :: proc() -> u16 {
	raw: [2]u8
	crypto.rand_bytes(raw[:])
	return (u16(raw[0]) << 8) | u16(raw[1])
}

ascii_lower :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

// names_equal compares DNS names case-insensitively, ignoring one trailing dot.
@(require_results)
names_equal :: proc(a, b: string) -> bool {
	aa := a
	bb := b
	if len(aa) > 0 && aa[len(aa) - 1] == '.' {
		aa = aa[:len(aa) - 1]
	}
	if len(bb) > 0 && bb[len(bb) - 1] == '.' {
		bb = bb[:len(bb) - 1]
	}
	if len(aa) != len(bb) {
		return false
	}
	for i in 0 ..< len(aa) {
		if ascii_lower(aa[i]) != ascii_lower(bb[i]) {
			return false
		}
	}
	return true
}

// encode_name writes name as uncompressed DNS wire labels into dst and returns
// the number of bytes written. A trailing dot is accepted.
@(require_results)
encode_name :: proc(dst: []u8, name: string) -> (n: int, err: Error) {
	if len(name) == 0 {
		return 0, .Invalid_Name
	}
	if name == "." {
		if len(dst) < 1 {
			return 0, .Buffer_Too_Small
		}
		dst[0] = 0
		return 1, .None
	}
	body := name
	if body[len(body) - 1] == '.' {
		body = body[:len(body) - 1]
	}
	if len(body) == 0 {
		return 0, .Invalid_Name
	}
	out := 0
	label_start := 0
	wire_used := 0
	for i := 0; i <= len(body); i += 1 {
		if i < len(body) && body[i] != '.' {
			continue
		}
		label_len := i - label_start
		if label_len == 0 {
			return 0, .Invalid_Name
		}
		if label_len > MAX_LABEL_LEN {
			return 0, .Label_Too_Long
		}
		if wire_used + 1 + label_len > MAX_NAME_LEN - 1 {
			return 0, .Name_Too_Long
		}
		if out + 1 + label_len + 1 > len(dst) {
			return 0, .Buffer_Too_Small
		}
		dst[out] = u8(label_len)
		out += 1
		copy(dst[out:out + label_len], body[label_start:i])
		out += label_len
		wire_used += 1 + label_len
		label_start = i + 1
	}
	if out + 1 > len(dst) {
		return 0, .Buffer_Too_Small
	}
	dst[out] = 0
	out += 1
	return out, .None
}

// encode_query writes an A/AAAA (or other) DNS query into dst. With edns_udp_size
// non-zero it appends an EDNS0 OPT record advertising that UDP payload size.
@(require_results)
encode_query :: proc(
	dst: []u8,
	id: u16,
	name: string,
	qtype: Record_Type,
	edns_udp_size: u16 = EDNS0_UDP_SIZE,
) -> (packet: []u8, err: Error) {
	if len(dst) < 12 {
		return nil, .Buffer_Too_Small
	}
	for i in 0 ..< 12 {
		dst[i] = 0
	}
	write_u16(dst, 0, id)
	write_u16(dst, 2, 0x0100) // RD
	write_u16(dst, 4, 1) // QDCOUNT
	if edns_udp_size != 0 {
		write_u16(dst, 10, 1) // ARCOUNT
	}
	qname_len, nerr := encode_name(dst[12:], name)
	if nerr != .None {
		return nil, nerr
	}
	off := 12 + qname_len
	extra := 4
	if edns_udp_size != 0 {
		extra += 11
	}
	if off + extra > len(dst) {
		return nil, .Buffer_Too_Small
	}
	write_u16(dst, off, u16(qtype))
	write_u16(dst, off + 2, CLASS_IN)
	off += 4
	if edns_udp_size != 0 {
		dst[off] = 0 // root owner name
		write_u16(dst, off + 1, u16(Record_Type.OPT))
		write_u16(dst, off + 3, edns_udp_size)
		write_u16(dst, off + 5, 0) // extended rcode/version/flags
		write_u16(dst, off + 7, 0)
		write_u16(dst, off + 9, 0) // RDLENGTH
		off += 11
	}
	return dst[:off], .None
}

// build_query allocates an EDNS0 query with a random transaction ID.
@(require_results)
build_query :: proc(
	name: string,
	qtype: Record_Type,
	allocator := context.allocator,
) -> (packet: []u8, id: u16, err: Error) {
	id = random_transaction_id()
	scratch, merr := make([]u8, MAX_QUERY_PACKET, allocator)
	if merr != nil {
		return nil, id, .No_Memory
	}
	defer delete(scratch, allocator)
	encoded, eerr := encode_query(scratch, id, name, qtype)
	if eerr != .None {
		return nil, id, eerr
	}
	out, oerr := make([]u8, len(encoded), allocator)
	if oerr != nil {
		return nil, id, .No_Memory
	}
	copy(out, encoded)
	return out, id, .None
}

// parse_header decodes the 12-byte DNS header.
@(require_results)
parse_header :: proc(data: []u8) -> (h: Header, err: Error) {
	if len(data) < 12 {
		return {}, .Truncated
	}
	h.id = read_u16(data, 0)
	h.flags = read_u16(data, 2)
	h.is_response = (h.flags & 0x8000) != 0
	h.opcode = u8((h.flags >> 11) & 0x0f)
	h.authoritative = (h.flags & 0x0400) != 0
	h.truncated = (h.flags & 0x0200) != 0
	h.recursion_desired = (h.flags & 0x0100) != 0
	h.recursion_available = (h.flags & 0x0080) != 0
	h.rcode = Rcode(h.flags & 0x000f)
	h.question_count = read_u16(data, 4)
	h.answer_count = read_u16(data, 6)
	h.authority_count = read_u16(data, 8)
	h.additional_count = read_u16(data, 10)
	return h, .None
}

MAX_POINTER_HOPS :: 64

// decode_name decodes a possibly compressed name starting at offset in packet
// into out. consumed is the number of bytes used at offset in the packet. The
// returned name is a view into out (without a trailing dot; root is ".").
@(require_results)
decode_name :: proc(packet: []u8, offset: int, out: []u8) -> (consumed: int, name: string, err: Error) {
	if offset < 0 || offset >= len(packet) {
		return 0, "", .Truncated
	}
	pos := offset
	out_len := 0
	wire_used := 0
	jumped := false
	jumps := 0
	seen: [MAX_POINTER_HOPS]int
	for {
		if pos < 0 || pos >= len(packet) {
			return 0, "", .Truncated
		}
		b := packet[pos]
		if b == 0 {
			if !jumped {
				consumed = pos - offset + 1
			}
			if out_len == 0 {
				if len(out) < 1 {
					return 0, "", .Buffer_Too_Small
				}
				out[0] = '.'
				return consumed, string(out[:1]), .None
			}
			return consumed, string(out[:out_len]), .None
		}
		top := b & 0xc0
		if top == 0xc0 {
			if pos + 1 >= len(packet) {
				return 0, "", .Truncated
			}
			target := (int(b & 0x3f) << 8) | int(packet[pos + 1])
			if target >= len(packet) {
				return 0, "", .Compression_Bounds
			}
			for j in 0 ..< jumps {
				if seen[j] == target {
					return 0, "", .Compression_Loop
				}
			}
			if jumps >= MAX_POINTER_HOPS {
				return 0, "", .Compression_Loop
			}
			seen[jumps] = target
			jumps += 1
			if !jumped {
				consumed = pos - offset + 2
				jumped = true
			}
			pos = target
			continue
		}
		if top != 0 {
			return 0, "", .Bad_Label
		}
		label_len := int(b)
		if label_len > MAX_LABEL_LEN {
			return 0, "", .Bad_Label
		}
		if pos + 1 + label_len > len(packet) {
			return 0, "", .Truncated
		}
		wire_used += 1 + label_len
		if wire_used > MAX_NAME_LEN - 1 {
			return 0, "", .Name_Too_Long
		}
		need := label_len
		if out_len > 0 {
			need += 1
		}
		if out_len + need > len(out) {
			return 0, "", .Buffer_Too_Small
		}
		if out_len > 0 {
			out[out_len] = '.'
			out_len += 1
		}
		copy(out[out_len:out_len + label_len], packet[pos + 1:pos + 1 + label_len])
		out_len += label_len
		pos += 1 + label_len
	}
}

store_name :: proc(msg: ^Parsed_Message, name: string) -> (off: u16, length: u16, err: Error) {
	if msg.name_len + len(name) > len(msg.name_buf) {
		return 0, 0, .Too_Many_Records
	}
	off = u16(msg.name_len)
	length = u16(len(name))
	copy(msg.name_buf[msg.name_len:msg.name_len + len(name)], name)
	msg.name_len += len(name)
	return off, length, .None
}

// parse_question_at parses one question at pos^ and advances pos^.
parse_question_at :: proc(data: []u8, pos: ^int, msg: ^Parsed_Message, index: int) -> Error {
	tmp: [MAX_NAME_LEN]u8
	consumed, name, derr := decode_name(data, pos^, tmp[:])
	if derr != .None {
		return derr
	}
	start := pos^
	if consumed < 0 || start + consumed > len(data) - 4 {
		return .Truncated
	}
	qoff := start + consumed
	qtype := Record_Type(read_u16(data, qoff))
	qclass := read_u16(data, qoff + 2)
	pos^ = qoff + 4
	if index == 0 && msg != nil {
		off, length, serr := store_name(msg, name)
		if serr != .None {
			return serr
		}
		msg.has_question = true
		msg.question_name_off = off
		msg.question_name_len = length
		msg.question_type = qtype
		msg.question_class = qclass
	}
	return .None
}

parse_record_at :: proc(data: []u8, pos: ^int, msg: ^Parsed_Message) -> Error {
	tmp: [MAX_NAME_LEN]u8
	consumed, name, derr := decode_name(data, pos^, tmp[:])
	if derr != .None {
		return derr
	}
	start := pos^
	if consumed < 0 || start + consumed > len(data) - 10 {
		return .Truncated
	}
	rec_off := start + consumed
	rtype := Record_Type(read_u16(data, rec_off))
	class := read_u16(data, rec_off + 2)
	ttl := (u32(read_u16(data, rec_off + 4)) << 16) | u32(read_u16(data, rec_off + 6))
	rdlen := int(read_u16(data, rec_off + 8))
	rdata := rec_off + 10
	if rdata > len(data) || rdlen > len(data) - rdata {
		return .Truncated
	}
	rec: Parsed_Record
	rec.rtype = rtype
	rec.class = class
	rec.ttl = ttl
	if msg != nil && msg.answer_count < MAX_PARSED_RECORDS {
		off, length, serr := store_name(msg, name)
		if serr != .None {
			return serr
		}
		rec.name_off = off
		rec.name_len = length
	}
	switch rtype {
	case .A:
		if rdlen != 4 {
			return .Bad_Record
		}
		b: [4]u8
		copy(b[:], data[rdata:rdata + 4])
		rec.address = net.IP4_Address(b)
	case .AAAA:
		if rdlen != 16 {
			return .Bad_Record
		}
		words: [8]u16be
		for i in 0 ..< 8 {
			hi := u16(data[rdata + i * 2])
			lo := u16(data[rdata + i * 2 + 1])
			words[i] = u16be((hi << 8) | lo)
		}
		rec.address = net.IP6_Address(words)
	case .CNAME:
		target_buf: [MAX_NAME_LEN]u8
		tconsumed, target, terr := decode_name(data, rdata, target_buf[:])
		if terr != .None {
			return terr
		}
		if tconsumed < 0 || tconsumed > rdlen {
			return .Bad_Record
		}
		if msg != nil && msg.answer_count < MAX_PARSED_RECORDS {
			toff, tlen, serr := store_name(msg, target)
			if serr != .None {
				return serr
			}
			rec.target_off = toff
			rec.target_len = tlen
		}
	case .NS, .SOA, .PTR, .MX, .TXT, .SRV, .OPT:
		// Validated only by RDLENGTH bounds.
	}
	if msg != nil && msg.answer_count < MAX_PARSED_RECORDS {
		msg.answers[msg.answer_count] = rec
		msg.answer_count += 1
	}
	pos^ = rdata + rdlen
	return .None
}

// parse_message decodes a complete DNS message into fixed storage out.
@(require_results)
parse_message :: proc(data: []u8, out: ^Parsed_Message) -> Error {
	if out == nil {
		return .Invalid_Config
	}
	h, herr := parse_header(data)
	if herr != .None {
		return herr
	}
	out^ = {}
	out.header = h
	pos := 12
	for i in 0 ..< int(h.question_count) {
		if err := parse_question_at(data, &pos, out, i); err != .None {
			return err
		}
	}
	for _ in 0 ..< int(h.answer_count) {
		if err := parse_record_at(data, &pos, out); err != .None {
			return err
		}
	}
	for _ in 0 ..< int(h.authority_count) + int(h.additional_count) {
		if err := parse_record_at(data, &pos, nil); err != .None {
			return err
		}
	}
	return .None
}

// message_question_name returns the decoded question name (borrowed from m).
@(require_results)
message_question_name :: proc(m: ^Parsed_Message) -> string {
	if !m.has_question {
		return ""
	}
	return string(m.name_buf[m.question_name_off:m.question_name_off + m.question_name_len])
}

// message_record_name returns the decoded owner name of answer index.
@(require_results)
message_record_name :: proc(m: ^Parsed_Message, index: int) -> string {
	if index < 0 || index >= m.answer_count {
		return ""
	}
	rec := m.answers[index]
	return string(m.name_buf[rec.name_off:rec.name_off + rec.name_len])
}

// message_record_target returns the decoded CNAME target of answer index.
@(require_results)
message_record_target :: proc(m: ^Parsed_Message, index: int) -> string {
	if index < 0 || index >= m.answer_count {
		return ""
	}
	rec := m.answers[index]
	if rec.rtype != .CNAME {
		return ""
	}
	return string(m.name_buf[rec.target_off:rec.target_off + rec.target_len])
}

// response_matches checks that m is a response to the given query ID, name and type.
@(require_results)
response_matches :: proc(m: ^Parsed_Message, id: u16, name: string, qtype: Record_Type) -> bool {
	if m == nil || !m.header.is_response || m.header.id != id {
		return false
	}
	if !m.has_question || m.question_class != CLASS_IN || m.question_type != qtype {
		return false
	}
	return names_equal(message_question_name(m), name)
}

// response_matches_raw validates ID, response bit, single question and question
// fields directly on packet bytes without requiring the full answer parse.
@(require_results)
response_matches_raw :: proc(data: []u8, h: Header, id: u16, name: string, qtype: Record_Type) -> bool {
	if !h.is_response || h.id != id || h.question_count != 1 {
		return false
	}
	tmp: [MAX_NAME_LEN]u8
	consumed, qname, err := decode_name(data, 12, tmp[:])
	if err != .None || consumed < 0 || 12 + consumed > len(data) - 4 {
		return false
	}
	qoff := 12 + consumed
	if read_u16(data, qoff) != u16(qtype) || read_u16(data, qoff + 2) != CLASS_IN {
		return false
	}
	return names_equal(qname, name)
}
