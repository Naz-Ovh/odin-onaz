// Packets, PSI tables (PAT, PMT) and finding the program. The packet
// reader re-synchronises on garbage by scanning for the next sync
// byte; a partial last packet is dropped, as in Rust.

package mux

TS_PACKET :: 188
TS_SYNC :: 0x47
// TS_PROBE_LIMIT bounds the bytes scanned for the first PAT + PMT.
TS_PROBE_LIMIT :: 16 << 20
// TS_MAX_GAP: larger decode-time jumps are discontinuities, not gaps.
TS_MAX_GAP :: 10 * 90_000

TS_STREAM_H264 :: 0x1b
TS_STREAM_AAC :: 0x0f

ts_is_video :: proc "contextless" (stream_type: u8) -> bool {
	switch stream_type {
	case 0x01, 0x02, 0x10, 0x1b, 0x24, 0x42, 0xea, 0xdb:
		return true
	case:
		return false
	}
}

ts_is_audio :: proc "contextless" (stream_type: u8) -> bool {
	switch stream_type {
	case 0x03, 0x04, 0x0f, 0x11, 0x81, 0x87, 0xcf, 0xc1:
		return true
	case:
		return false
	}
}

ts_stream_encrypted :: proc "contextless" (stream_type: u8) -> bool {
	return stream_type == 0xdb || stream_type == 0xcf || stream_type == 0xc1
}

// Ts_Packet is one TS packet. raw and payload slice into the reader
// buffer and are only valid until the next ts_packets_next call;
// payload is empty for transport-error and adaptation-only packets.
Ts_Packet :: struct {
	raw:     []byte,
	pos:     u64,
	pid:     u16,
	pusi:    bool,
	payload: []byte,
}

// Ts_Packets is the sequential packet reader. It owns its
// Concat_Reader; close it with ts_packets_close.
Ts_Packets :: struct {
	reader:   Concat_Reader,
	buf:      [TS_PACKET]byte,
	pos:      u64,
	next_pos: u64,
}

ts_packets_new :: proc(input: Input, allocator := context.allocator) -> (packets: Ts_Packets, err: Error) {
	reader, rerr := concat_reader_open(input, allocator)
	if rerr != nil {
		return {}, rerr
	}
	return Ts_Packets{reader = reader}, nil
}

ts_packets_close :: proc(packets: ^Ts_Packets) {
	concat_reader_close(&packets.reader)
}

// ts_packets_offset is the byte position just past the last packet read.
ts_packets_offset :: proc(packets: ^Ts_Packets) -> u64 {
	return packets.next_pos
}

ts_read_full :: proc(reader: ^Concat_Reader, buf: []byte) -> (filled: bool, err: Error) {
	filled_count := 0
	for filled_count < len(buf) {
		n, rerr := concat_reader_read(reader, buf[filled_count:])
		if rerr != nil {
			return false, rerr
		}
		if n == 0 {
			// A partial last packet is dropped.
			return false, nil
		}
		filled_count += n
	}
	return true, nil
}

// ts_packets_next reads the next packet into packet_out, skipping
// garbage by re-synchronising on the next sync byte. has is false at
// the end of the input.
ts_packets_next :: proc(packets: ^Ts_Packets, packet_out: ^Ts_Packet) -> (has: bool, err: Error) {
	for {
		filled_ok, ferr := ts_read_full(&packets.reader, packets.buf[:])
		if ferr != nil {
			return false, ferr
		}
		if !filled_ok {
			return false, nil
		}
		packets.pos = packets.next_pos
		if packets.buf[0] != TS_SYNC {
			skip_found := -1
			for i in 1 ..< TS_PACKET {
				if packets.buf[i] == TS_SYNC {
					skip_found = i - 1
					break
				}
			}
			if skip_found < 0 {
				packets.next_pos += TS_PACKET
				continue
			}
			packets.next_pos += u64(1 + skip_found)
			if serr := concat_reader_seek(&packets.reader, packets.next_pos); serr != nil {
				return false, serr
			}
			continue
		}
		packets.next_pos += TS_PACKET
		break
	}
	raw := packets.buf[:]
	if raw[1] & 0x80 != 0 {
		// Transport error indicator: return an empty payload.
		packet_out^ = Ts_Packet{raw = raw, pos = packets.pos, pid = 0x1fff, payload = []byte{}}
		return true, nil
	}
	pid := ((u16(raw[1]) & 0x1f) << 8) | u16(raw[2])
	pusi := raw[1] & 0x40 != 0
	afc := (raw[3] >> 4) & 3
	start := 4
	if afc & 2 != 0 {
		start += 1 + int(raw[4])
	}
	payload: []byte = []byte{}
	if afc & 1 != 0 && start < TS_PACKET {
		payload = raw[start:]
	}
	packet_out^ = Ts_Packet{raw = raw, pos = packets.pos, pid = pid, pusi = pusi, payload = payload}
	return true, nil
}

// ts_section returns the PSI section in a PUSI packet payload (after
// the pointer field), bounded by its declared length.
ts_section :: proc(payload: []byte) -> (section: []byte, ok: bool) {
	if len(payload) == 0 {
		return nil, false
	}
	pointer := int(payload[0])
	if 1 + pointer > len(payload) {
		return nil, false
	}
	rest := payload[1 + pointer:]
	if len(rest) < 3 {
		return nil, false
	}
	section_len := (int(rest[1] & 0x0f) << 8) | int(rest[2])
	total := 3 + section_len
	if total > len(rest) {
		return nil, false
	}
	return rest[:total], true
}

// Pat_Entry is one PAT row: (program number, PMT PID).
Pat_Entry :: struct {
	program: u16,
	pmt_pid: u16,
}

// ts_parse_pat parses a PAT section into its program rows. A malformed
// section yields an empty list. The returned dynamic is owned.
ts_parse_pat :: proc(section: []byte, allocator := context.allocator) -> (entries: [dynamic]Pat_Entry, err: Error) {
	out_values, aerr := make([dynamic]Pat_Entry, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	if len(section) == 0 || section[0] != 0 || len(section) < 12 {
		return out_values, nil
	}
	body_len := len(section) - 12
	entry_total := body_len / 4
	for i in 0 ..< entry_total {
		at := 8 + i * 4
		program := (u16(section[at]) << 8) | u16(section[at + 1])
		pmt_pid := ((u16(section[at + 2]) & 0x1f) << 8) | u16(section[at + 3])
		if program == 0 {
			continue
		}
		if aerr2 := safe_append(&out_values, Pat_Entry{program = program, pmt_pid = pmt_pid}); aerr2 != nil {
			delete(out_values)
			return {}, aerr2
		}
	}
	return out_values, nil
}

// Ts_Stream is one PMT stream row; info is an owned copy of the raw
// ES_info descriptors.
Ts_Stream :: struct {
	stream_type: u8,
	pid:         u16,
	info:        []byte,
}

// Ts_Program is a parsed PMT program; freed with free_ts_program.
Ts_Program :: struct {
	number:  u16,
	pmt_pid: u16,
	pcr_pid: u16,
	streams: [dynamic]Ts_Stream,
}

free_ts_program :: proc(program: ^Ts_Program, allocator := context.allocator) {
	for i in 0 ..< len(program.streams) {
		if len(program.streams[i].info) > 0 {
			delete(program.streams[i].info, allocator)
		}
	}
	destroy_dynamic(&program.streams)
}

// ts_parse_pmt parses a PMT section into (pcr_pid, streams). ok is
// false for a malformed section; streams is owned either way.
ts_parse_pmt :: proc(section: []byte, allocator := context.allocator) -> (pcr_pid: u16, streams: [dynamic]Ts_Stream, ok: bool, err: Error) {
	out_values, aerr := make([dynamic]Ts_Stream, 0, 4, allocator)
	if aerr != nil {
		return 0, {}, false, aerr
	}
	if len(section) == 0 || section[0] != 2 || len(section) < 16 {
		return 0, out_values, false, nil
	}
	pcr_pid = ((u16(section[8]) & 0x1f) << 8) | u16(section[9])
	program_info_len := (int(section[10] & 0x0f) << 8) | int(section[11])
	rest_start := 12 + program_info_len
	rest_end := len(section) - 4
	if rest_start > rest_end {
		delete(out_values)
		return 0, {}, false, nil
	}
	pos := rest_start
	for rest_end - pos >= 5 {
		es_len := (int(section[pos + 3] & 0x0f) << 8) | int(section[pos + 4])
		info_start := pos + 5
		info_end := info_start + es_len
		if info_end > rest_end {
			delete(out_values)
			return 0, {}, false, nil
		}
		info_copy, cerr := copy_bytes(section[info_start:info_end], allocator)
		if cerr != nil {
			for i in 0 ..< len(out_values) {
				if len(out_values[i].info) > 0 {
					delete(out_values[i].info, allocator)
				}
			}
			delete(out_values)
			return 0, {}, false, cerr
		}
		stream_row := Ts_Stream{
			stream_type = section[pos],
			pid = ((u16(section[pos + 1]) & 0x1f) << 8) | u16(section[pos + 2]),
			info = info_copy,
		}
		if aerr2 := safe_append(&out_values, stream_row); aerr2 != nil {
			if len(info_copy) > 0 {
				delete(info_copy, allocator)
			}
			for i in 0 ..< len(out_values) {
				if len(out_values[i].info) > 0 {
					delete(out_values[i].info, allocator)
				}
			}
			delete(out_values)
			return 0, {}, false, aerr2
		}
		pos = info_end
	}
	return pcr_pid, out_values, true, nil
}

// ts_probe_program finds the first program (PAT then PMT), scanning at
// most TS_PROBE_LIMIT bytes of packets. The program is owned.
ts_probe_program :: proc(input: Input, allocator := context.allocator) -> (program: Ts_Program, err: Error) {
	packets, perr := ts_packets_new(input, allocator)
	if perr != nil {
		return {}, perr
	}
	defer ts_packets_close(&packets)
	pmt_ref: Maybe(Pat_Entry)
	packet: Ts_Packet
	for {
		has_packet, nerr := ts_packets_next(&packets, &packet)
		if nerr != nil {
			return {}, nerr
		}
		if !has_packet {
			break
		}
		if packet.pos > TS_PROBE_LIMIT {
			break
		}
		if !packet.pusi {
			continue
		}
		if packet.pid == 0 && pmt_ref == nil {
			section_bytes, section_ok := ts_section(packet.payload)
			if !section_ok {
				continue
			}
			entries, aerr := ts_parse_pat(section_bytes, allocator)
			if aerr != nil {
				return {}, aerr
			}
			entry_count := len(entries)
			if entry_count > 0 {
				pmt_ref = entries[0]
			}
			delete(entries)
		} else if pmt_ref != nil && packet.pid == pmt_ref.(Pat_Entry).pmt_pid {
			section_bytes, section_ok := ts_section(packet.payload)
			if !section_ok {
				continue
			}
			pcr_pid, streams, pmt_ok, perr2 := ts_parse_pmt(section_bytes, allocator)
			if perr2 != nil {
				return {}, perr2
			}
			if !pmt_ok {
				continue
			}
			ref := pmt_ref.(Pat_Entry)
			return Ts_Program{number = ref.program, pmt_pid = ref.pmt_pid, pcr_pid = pcr_pid, streams = streams}, nil
		}
	}
	return {}, Mux_Error.No_Program
}