// The audio to interleave into a TS mux: PES packets of another TS
// file, or ADTS frames packetised into PES/TS packets (IDM's jts
// ConvertAACtoTS2 path).

package mux

import "base:runtime"

// Ts_Raw_Packet is one whole 188-byte TS packet.
Ts_Raw_Packet :: [TS_PACKET]byte

// Ts_Feed_Stats tracks PES times written by an audio feed.
Ts_Feed_Stats :: struct {
	first: Maybe(i64),
	last:  Maybe(i64),
	count: int,
}

ts_feed_stats_note :: proc(stats: ^Ts_Feed_Stats, time: Maybe(i64)) {
	if time != nil {
		if stats.first == nil {
			stats.first = time
		}
		stats.last = time
	}
	stats.count += 1
}

// Ts_Packet_Group is one audio PES group: its time and raw packets.
Ts_Packet_Group :: struct {
	time:    Maybe(i64),
	packets: [dynamic]Ts_Raw_Packet,
}

// Ts_Ts_Audio is audio from another TS file: whole PES groups of
// packets, PID rewritten to out_pid.
Ts_Ts_Audio :: struct {
	packets: Ts_Packets,
	pid:     u16,
	out_pid: u16,
	unwrap:  Ts_Unwrap,
	group:   Maybe(Ts_Packet_Group),
	stash:   Maybe(Ts_Raw_Packet),
	ended:   bool,
	read:    u64,
	stats:   Ts_Feed_Stats,
}

ts_ts_audio_new :: proc(input: Input, pid: u16, out_pid: u16, video_first: u64, allocator := context.allocator) -> (feed: Ts_Ts_Audio, err: Error) {
	packets_value, perr := ts_packets_new(input, allocator)
	if perr != nil {
		return {}, perr
	}
	unwrap_value: Ts_Unwrap
	_ = ts_unwrap(&unwrap_value, video_first)
	return Ts_Ts_Audio{
		packets = packets_value,
		pid = pid,
		out_pid = out_pid,
		unwrap = unwrap_value,
	}, nil
}

ts_ts_audio_free :: proc(feed: ^Ts_Ts_Audio) {
	ts_packets_close(&feed.packets)
	if feed.group != nil {
		group_value := feed.group.(Ts_Packet_Group)
		if cap(group_value.packets) > 0 {
			delete(group_value.packets)
		}
	}
}

ts_ts_audio_retag :: proc(feed: ^Ts_Ts_Audio, raw: ^Ts_Raw_Packet) {
	raw[1] = (raw[1] & 0xe0) | byte(feed.out_pid >> 8)
	raw[2] = byte(feed.out_pid)
}

// ts_payload_of returns the payload of a PUSI packet, if it has one.
ts_payload_of :: proc(raw: ^Ts_Raw_Packet) -> (payload: []byte, ok: bool) {
	if raw[1] & 0x40 == 0 {
		return nil, false
	}
	afc := (raw[3] >> 4) & 3
	start := 4
	if afc & 2 != 0 {
		start += 1 + int(raw[4])
	}
	if afc & 1 == 0 || start >= TS_PACKET {
		return nil, false
	}
	return raw[start:], true
}

ts_ts_audio_fill :: proc(feed: ^Ts_Ts_Audio, allocator := context.allocator) -> Error {
	if feed.group != nil || feed.ended {
		return nil
	}
	packets_list, aerr := make([dynamic]Ts_Raw_Packet, 0, 8, allocator)
	if aerr != nil {
		return aerr
	}
	if feed.stash != nil {
		stashed := feed.stash.(Ts_Raw_Packet)
		feed.stash = nil
		if aerr2 := safe_append(&packets_list, stashed); aerr2 != nil {
			delete(packets_list)
			return aerr2
		}
	}
	offset_before := ts_packets_offset(&feed.packets)
	packet: Ts_Packet
	for {
		has_packet, nerr := ts_packets_next(&feed.packets, &packet)
		if nerr != nil {
			delete(packets_list)
			return nerr
		}
		if !has_packet {
			feed.ended = true
			break
		}
		if packet.pid != feed.pid {
			continue
		}
		raw_copy: Ts_Raw_Packet
		copy(raw_copy[:], packet.raw)
		if packet.pusi && len(packets_list) > 0 {
			feed.stash = raw_copy
			break
		}
		if aerr := safe_append(&packets_list, raw_copy); aerr != nil {
			delete(packets_list)
			return aerr
		}
	}
	offset_now := ts_packets_offset(&feed.packets)
	next_read, add_ok := checked_add_u64(feed.read, offset_now - offset_before)
	if !add_ok {
		delete(packets_list)
		return Mux_Error.Overflow
	}
	feed.read = next_read
	if len(packets_list) > 0 {
		group_time: Maybe(i64)
		first_raw := packets_list[0]
		first_payload, payload_ok := ts_payload_of(&first_raw)
		if payload_ok {
			raw_time, time_ok := ts_pes_time(first_payload)
			if time_ok {
				group_time = ts_unwrap(&feed.unwrap, raw_time)
			}
		}
		for i in 0 ..< len(packets_list) {
			ts_ts_audio_retag(feed, &packets_list[i])
		}
		feed.group = Ts_Packet_Group{time = group_time, packets = packets_list}
	} else {
		delete(packets_list)
	}
	return nil
}

ts_ts_audio_write_until :: proc(feed: ^Ts_Ts_Audio, time_limit: i64, out: ^Paced_Writer, allocator := context.allocator) -> Error {
	for {
		if ferr := ts_ts_audio_fill(feed, allocator); ferr != nil {
			return ferr
		}
		group_maybe := feed.group
		if group_maybe == nil {
			return nil
		}
		group_value := group_maybe.(Ts_Packet_Group)
		if group_value.time != nil && group_value.time.(i64) > time_limit {
			return nil
		}
		feed.group = nil
		ts_feed_stats_note(&feed.stats, group_value.time)
		write_err: Error = nil
		for raw_packet in group_value.packets {
			packet_copy := raw_packet
			if werr := paced_write(out, packet_copy[:]); werr != nil {
				write_err = werr
				break
			}
		}
		if cap(group_value.packets) > 0 {
			delete(group_value.packets)
		}
		if write_err != nil {
			return write_err
		}
	}
}

// Ts_Adts_Queue_Entry is one packetised audio PES ready to write.
Ts_Adts_Queue_Entry :: struct {
	time:    i64,
	payload: [dynamic]byte,
}

// Ts_Adts_Audio is raw ADTS packetised into PES/TS packets.
Ts_Adts_Audio :: struct {
	reader:    Concat_Reader,
	frames:    Ts_Adts_Frames,
	out_pid:   u16,
	cc:        u8,
	base:      i64,
	clock:     Maybe(i64),
	queue:     [dynamic]Ts_Adts_Queue_Entry,
	ended:     bool,
	read:      u64,
	stats:     Ts_Feed_Stats,
	buf:       []byte,
	allocator: runtime.Allocator,
}

ts_adts_audio_new :: proc(input: Input, out_pid: u16, video_first: u64, allocator := context.allocator) -> (feed: Ts_Adts_Audio, err: Error) {
	if video_first > u64(max(i64)) {
		return {}, Mux_Error.Does_Not_Fit
	}
	frames_value, ferr := ts_adts_frames_new(allocator)
	if ferr != nil {
		return {}, ferr
	}
	reader_value, rerr := concat_reader_open(input, allocator)
	if rerr != nil {
		ts_adts_frames_free(&frames_value)
		return {}, rerr
	}
	queue_value, qerr := make([dynamic]Ts_Adts_Queue_Entry, 0, 4, allocator)
	if qerr != nil {
		concat_reader_close(&reader_value)
		ts_adts_frames_free(&frames_value)
		return {}, qerr
	}
	buf_value, berr := make([]byte, 64 * 1024, allocator)
	if berr != nil {
		concat_reader_close(&reader_value)
		ts_adts_frames_free(&frames_value)
		delete(queue_value)
		return {}, berr
	}
	ts_adts_share_epoch(&frames_value, video_first)
	return Ts_Adts_Audio{
		reader = reader_value,
		frames = frames_value,
		out_pid = out_pid,
		base = i64(video_first),
		queue = queue_value,
		buf = buf_value,
		allocator = allocator,
	}, nil
}

ts_adts_audio_free :: proc(feed: ^Ts_Adts_Audio) {
	concat_reader_close(&feed.reader)
	ts_adts_frames_free(&feed.frames)
	for entry in feed.queue {
		entry_copy := entry
		if cap(entry_copy.payload) > 0 {
			delete(entry_copy.payload)
		}
	}
	if cap(feed.queue) > 0 {
		delete(feed.queue)
	}
	if len(feed.buf) > 0 {
		delete(feed.buf, feed.allocator)
	}
}

// ts_adts_header builds the 7-byte ADTS header (no CRC) for a frame
// with payload bytes. A frame past the 13-bit length field is an error.
ts_adts_header :: proc(header: ^Adts, payload: int) -> (header_bytes: [7]byte, err: Error) {
	if payload < 0 {
		return header_bytes, Mux_Error.Does_Not_Fit
	}
	total_len, add_ok := checked_add_u64(u64(payload), 7)
	if !add_ok || total_len > u64(max(u16)) {
		return header_bytes, Mux_Error.Does_Not_Fit
	}
	length_value := u16(total_len)
	if length_value >= 1 << 13 {
		return header_bytes, Mux_Error.Does_Not_Fit
	}
	object_part := u16(header.object_type)
	if object_part > 0 {
		object_part -= 1
	}
	blocks_part := u16(header.blocks)
	if blocks_part > 0 {
		blocks_part -= 1
	}
	header_bytes = [7]byte{
		0xff,
		0xf1,
		byte((object_part << 6) | (u16(header.rate_index) << 2) | (u16(header.channels) >> 2)),
		byte((u16(header.channels & 3) << 6) | ((length_value >> 11) & 3)),
		byte(length_value >> 3),
		byte(((length_value & 7) << 5) | 0x1f),
		byte(0xfc | blocks_part),
	}
	return header_bytes, nil
}

ts_splice_insert :: proc(out: ^[dynamic]byte, at: int, data: []byte) -> Error {
	old_len := len(out^)
	new_len, add_ok := checked_add_u64(u64(old_len), u64(len(data)))
	if !add_ok || new_len > u64(max(int)) {
		return Mux_Error.Overflow
	}
	if rerr := resize(out, int(new_len)); rerr != nil {
		return rerr
	}
	copy(out^[at + len(data):int(new_len)], out^[at:old_len])
	copy(out^[at:], data)
	return nil
}

// ts_adts_audio_fill makes sure the next PES (of up to TS_FRAMES_PER_PES
// frames) is queued.
ts_adts_audio_fill :: proc(feed: ^Ts_Adts_Audio) -> Error {
	for len(feed.queue) == 0 {
		payload_value, perr := make([dynamic]byte, 0, 8192, feed.allocator)
		if perr != nil {
			return perr
		}
		queued_time: Maybe(i64)
		frames_done := 0
		fill_err: Error = nil
		for frames_done < TS_FRAMES_PER_PES {
			start_at := len(payload_value)
			audio_frame, has_frame, ferr := ts_adts_next(&feed.frames, &payload_value, feed.ended)
			if ferr != nil {
				fill_err = ferr
				break
			}
			if has_frame {
				frame_header := audio_frame.header
				header_bytes, herr := ts_adts_header(&frame_header, audio_frame.size)
				if herr != nil {
					fill_err = herr
					break
				}
				// Put the ADTS header back: TS carries whole frames.
				if serr := ts_splice_insert(&payload_value, start_at, header_bytes[:]); serr != nil {
					fill_err = serr
					break
				}
				ticks := i64(adts_samples(&frame_header)) * 90_000 / i64(adts_sample_rate(&frame_header))
				frame_time := feed.base
				if audio_frame.time != nil {
					frame_time = audio_frame.time.(i64)
				} else if feed.clock != nil {
					frame_time = feed.clock.(i64)
				}
				// Saturating affects only timestamps, never byte sizes.
				feed.clock = saturating_add_i64(frame_time, ticks)
				if queued_time == nil {
					queued_time = frame_time
				}
				frames_done += 1
				continue
			}
			if feed.ended {
				break
			}
			n_read, rerr := concat_reader_read(&feed.reader, feed.buf)
			if rerr != nil {
				fill_err = rerr
				break
			}
			next_read, add_ok := checked_add_u64(feed.read, u64(n_read))
			if !add_ok {
				fill_err = Mux_Error.Overflow
				break
			}
			feed.read = next_read
			if n_read == 0 {
				feed.ended = true
			} else {
				if perr2 := ts_adts_frames_push(&feed.frames, feed.buf[:n_read], nil); perr2 != nil {
					fill_err = perr2
					break
				}
			}
		}
		if fill_err != nil {
			delete(payload_value)
			return fill_err
		}
		if queued_time == nil {
			// Ended with no frames left.
			delete(payload_value)
			return nil
		}
		entry := Ts_Adts_Queue_Entry{time = queued_time.(i64), payload = payload_value}
		if aerr := safe_append(&feed.queue, entry); aerr != nil {
			delete(payload_value)
			return aerr
		}
	}
	return nil
}

// ts_adts_packetise appends one PES's TS packets to out.
ts_adts_packetise :: proc(feed: ^Ts_Adts_Audio, time_value: i64, payload: []byte, out: ^[dynamic]byte) -> Error {
	pes_value, perr := make([dynamic]byte, 0, len(payload) + 32, feed.allocator)
	if perr != nil {
		return perr
	}
	defer destroy_dynamic(&pes_value)
	if err := safe_append_slice(&pes_value, []byte{0, 0, 1, 0xc0, 0, 0, 0x80, 0x80, 5}); err != nil {
		return err
	}
	// The PTS is the time modulo 2^33 (two's complement keeps that
	// right for times before the epoch).
	pts_value := u64(time_value) & ((u64(1) << 33) - 1)
	pts_bytes := [5]byte{
		0x21 | byte((pts_value >> 29) & 0x0e),
		byte(pts_value >> 22),
		byte((pts_value >> 14) & 0xfe) | 1,
		byte(pts_value >> 7),
		byte((pts_value << 1) & 0xfe) | 1,
	}
	if err := safe_append_slice(&pes_value, pts_bytes[:]); err != nil {
		return err
	}
	// A PES longer than 64 KiB leaves its length 0 ("unbounded").
	declared_len := u64(len(payload)) + 8
	if declared_len <= u64(max(u16)) {
		pes_value[4] = byte(declared_len >> 8)
		pes_value[5] = byte(declared_len)
	}
	if err := safe_append_slice(&pes_value, payload); err != nil {
		return err
	}
	rest := pes_value[:]
	first_packet := true
	pid_high := byte(feed.out_pid >> 8)
	pid_low := byte(feed.out_pid)
	for len(rest) > 0 {
		packet_bytes: [TS_PACKET]byte
		for i in 0 ..< TS_PACKET {
			packet_bytes[i] = 0xff
		}
		packet_bytes[0] = TS_SYNC
		pusi_bit: byte = 0
		if first_packet {
			pusi_bit = 0x40
		}
		packet_bytes[1] = pusi_bit | pid_high
		packet_bytes[2] = pid_low
		room := TS_PACKET - 4
		if len(rest) >= room {
			packet_bytes[3] = 0x10 | feed.cc
			copy(packet_bytes[4:], rest[:room])
			rest = rest[room:]
		} else {
			// Adaptation field stuffing fills the last packet.
			stuffing := room - len(rest)
			packet_bytes[3] = 0x30 | feed.cc
			packet_bytes[4] = byte(stuffing - 1)
			if stuffing > 1 {
				packet_bytes[5] = 0
			}
			copy(packet_bytes[4 + stuffing:], rest)
			rest = rest[len(rest):]
		}
		feed.cc = (feed.cc + 1) & 0x0f
		first_packet = false
		if err := safe_append_slice(out, packet_bytes[:]); err != nil {
			return err
		}
	}
	return nil
}

ts_adts_audio_write_until :: proc(feed: ^Ts_Adts_Audio, time_limit: i64, out: ^Paced_Writer) -> Error {
	for {
		if ferr := ts_adts_audio_fill(feed); ferr != nil {
			return ferr
		}
		if len(feed.queue) == 0 {
			return nil
		}
		front_entry := feed.queue[0]
		if front_entry.time > time_limit {
			return nil
		}
		popped_entry := feed.queue[0]
		ordered_remove(&feed.queue, 0)
		ts_feed_stats_note(&feed.stats, popped_entry.time)
		packet_bytes, perr := make([dynamic]byte, 0, 4096, feed.allocator)
		if perr != nil {
			if cap(popped_entry.payload) > 0 {
				delete(popped_entry.payload)
			}
			return perr
		}
		packetise_err := ts_adts_packetise(feed, popped_entry.time, popped_entry.payload[:], &packet_bytes)
		if cap(popped_entry.payload) > 0 {
			delete(popped_entry.payload)
		}
		if packetise_err != nil {
			delete(packet_bytes)
			return packetise_err
		}
		write_err := paced_write(out, packet_bytes[:])
		delete(packet_bytes)
		if write_err != nil {
			return write_err
		}
	}
}

// Ts_Audio_Feed is the audio source of one mux: TS packets or ADTS.
Ts_Audio_Feed :: struct {
	is_adts: bool,
	ts:      Ts_Ts_Audio,
	adts:    Ts_Adts_Audio,
}

ts_audio_feed_free :: proc(feed: ^Ts_Audio_Feed) {
	if feed.is_adts {
		ts_adts_audio_free(&feed.adts)
	} else {
		ts_ts_audio_free(&feed.ts)
	}
}

ts_audio_feed_write_until :: proc(feed: ^Ts_Audio_Feed, time_limit: i64, out: ^Paced_Writer, allocator := context.allocator) -> Error {
	if feed.is_adts {
		return ts_adts_audio_write_until(&feed.adts, time_limit, out)
	}
	return ts_ts_audio_write_until(&feed.ts, time_limit, out, allocator)
}

ts_audio_feed_take_read :: proc(feed: ^Ts_Audio_Feed) -> u64 {
	if feed.is_adts {
		value := feed.adts.read
		feed.adts.read = 0
		return value
	}
	value := feed.ts.read
	feed.ts.read = 0
	return value
}

ts_audio_feed_stats :: proc(feed: ^Ts_Audio_Feed) -> Ts_Feed_Stats {
	if feed.is_adts {
		return feed.adts.stats
	}
	return feed.ts.stats
}