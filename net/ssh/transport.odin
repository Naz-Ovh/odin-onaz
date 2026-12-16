// Sans-I/O SSH transport state machine: version exchange, binary packet
// framing with sequence numbers, strict KEX enforcement, client and server
// key exchange, and re-keying. Event payloads borrow from recv_buf after
// in-place decryption; every packet path allocates nothing.
package ssh

import "core:crypto"
import "core:crypto/hash"

// DEFAULT_IDENT is the default client/server identification string.
DEFAULT_IDENT :: "SSH-2.0-OnazSSH_1.0"
// DEFAULT_MAX_PACKET_SIZE is the default packet_length ceiling.
DEFAULT_MAX_PACKET_SIZE :: 35000
// KEXINIT_MAX bounds a locally built KEXINIT payload.
KEXINIT_MAX :: 4096
// MAX_VERSION_LINE bounds the SSH-2.0- identification line.
MAX_VERSION_LINE :: 253

// Transport_Config configures a Transport. Zero ident and max_packet_size
// select the defaults. Optional algorithm strings override the defaults;
// they must remain valid for the lifetime of the transport.
Transport_Config :: struct {
	role:                  Role,
	ident:                 string,
	host_key:              ^Private_Key,
	verify_host_key:       proc(key_blob: []u8, user_data: rawptr) -> bool,
	max_packet_size:       int,
	user_data:             rawptr,
	kex_algorithms:        string,
	host_key_algorithms:   string,
	ciphers:               string,
	macs:                  string,
}

// Event_Kind classifies a transport_feed result event.
Event_Kind :: enum u8 {
	None,
	Need_Flush,
	KEX_Complete,
	Packet,
	Disconnect,
}

// Event reports one transport result; payload borrows from recv_buf.
Event :: struct {
	kind:            Event_Kind,
	msg_type:        u8,
	payload:         []u8,
	disconnect_code: u32,
}

// Kex_Phase is the internal transport key exchange progress.
Kex_Phase :: enum u8 {
	None,
	Wait_Peer_Kexinit,
	Wait_Peer_Init,
	Wait_Peer_Reply,
	Wait_Peer_Newkeys,
	Idle,
}

// Transport is the complete sans-I/O SSH transport state; zero value is valid
// and reports Invalid_State until transport_init.
Transport :: struct {
	initialized:       bool,
	cfg:               Transport_Config,
	role:              Role,
	max_packet_size:   int,
	ident_buf:         [MAX_VERSION_LINE]u8,
	ident_len:         int,
	peer_version_buf:  [MAX_VERSION_LINE]u8,
	peer_version_len:  int,
	peer_version_done: bool,
	version_skipped:   int,
	started:           bool,
	phase:             Kex_Phase,
	initial_done:      bool,
	strict_kex:        bool,
	skip_next_packet:  bool,
	my_kexinit_buf:    [KEXINIT_MAX]u8,
	my_kexinit_len:    int,
	peer_kexinit_buf:  [KEXINIT_MAX]u8,
	peer_kexinit_len:  int,
	negotiated:        Kex_Negotiated,
	kex:               Kex_Context,
	session_id:        [hash.MAX_DIGEST_SIZE]u8,
	session_id_len:    int,
	recv_seq:          u32,
	send_seq:          u32,
	recv_cipher:       Packet_Cipher,
	send_cipher:       Packet_Cipher,
	next_recv_cipher:  Packet_Cipher,
	next_send_cipher:  Packet_Cipher,
	sent_newkeys:      bool,
	recv_newkeys:      bool,
}

@(private, require_results)
starts_with_ssh_version :: proc(line: []u8) -> bool {
	prefix := "SSH-2.0-"
	if len(line) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if line[i] != prefix[i] {
			return false
		}
	}
	return true
}

@(private, require_results)
starts_with_ssh_any :: proc(line: []u8) -> bool {
	prefix := "SSH-"
	if len(line) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if line[i] != prefix[i] {
			return false
		}
	}
	return true
}

// transport_init validates cfg and prepares t for transport_start.
@(require_results)
transport_init :: proc(t: ^Transport, cfg: Transport_Config) -> Error {
	if t == nil {
		return .Invalid_Argument
	}
	crypto.zero_explicit(t, size_of(Transport))
	ident := cfg.ident
	if len(ident) == 0 {
		ident = DEFAULT_IDENT
	}
	if len(ident) > MAX_VERSION_LINE || !starts_with_ssh_version(transmute([]u8)ident) {
		return .Invalid_Argument
	}
	for i in 0 ..< len(ident) {
		c := ident[i]
		if c == '\r' || c == '\n' || c == 0 {
			return .Invalid_Argument
		}
	}
	mp := cfg.max_packet_size
	if mp < 0 || mp > 0x3fffffff {
		return .Invalid_Argument
	}
	if mp == 0 {
		mp = DEFAULT_MAX_PACKET_SIZE
	}
	if cfg.role == .Server && (cfg.host_key == nil || !cfg.host_key.valid) {
		return .Invalid_Argument
	}
	t.cfg = cfg
	t.role = cfg.role
	t.max_packet_size = mp
	copy(t.ident_buf[:len(ident)], transmute([]u8)ident)
	t.ident_len = len(ident)
	t.initialized = true
	return .None
}

// transport_reset zeroes all transport state, cipher/MAC/KEX secrets, and
// leaves t in its valid zero state (not initialized).
transport_reset :: proc(t: ^Transport) {
	if t == nil {
		return
	}
	crypto.zero_explicit(t, size_of(Transport))
}

@(private, require_results)
concat_kex_list :: proc(out: []u8, base_str: string, suffix_str: string) -> (int, Error) {
	base := transmute([]u8)base_str
	suffix := transmute([]u8)suffix_str
	need := len(base) + (1 if len(suffix) > 0 else 0) + len(suffix)
	if need > len(out) {
		return 0, .Output_Too_Small
	}
	pos := 0
	copy(out[pos:pos + len(base)], base)
	pos += len(base)
	if len(suffix) > 0 {
		out[pos] = ','
		pos += 1
		copy(out[pos:pos + len(suffix)], suffix)
		pos += len(suffix)
	}
	return pos, .None
}

@(private, require_results)
build_kexinit_payload :: proc(t: ^Transport, out: []u8, initial_proposal: bool) -> (n: int, err: Error) {
	rng: [16]u8 = {}
	crypto.rand_bytes(rng[:])
	w: Wire_Writer
	writer_init(&w, out)
	if e := writer_u8(&w, SSH_MSG_KEXINIT); e != .None {
		return 0, e
	}
	if e := writer_bytes(&w, rng[:]); e != .None {
		return 0, e
	}
	kex_base := t.cfg.kex_algorithms
	if len(kex_base) == 0 {
		kex_base = KEX_ALGS_DEFAULT
	}
	suffix := ""
	if initial_proposal {
		if t.role == .Client {
			suffix = "ext-info-c,kex-strict-c-v00@openssh.com"
		} else {
			suffix = "ext-info-s,kex-strict-s-v00@openssh.com"
		}
	}
	kex_buf: [512]u8 = {}
	klen, kerr := concat_kex_list(kex_buf[:], kex_base, suffix)
	if kerr != .None {
		return 0, kerr
	}
	if e := writer_name_list(&w, kex_buf[:klen]); e != .None {
		return 0, e
	}
	host_list := t.cfg.host_key_algorithms
	if len(host_list) == 0 {
		if t.role == .Server {
			switch t.cfg.host_key.kind {
			case .Ed25519:
				host_list = "ssh-ed25519"
			case .ECDSA_P256:
				host_list = "ecdsa-sha2-nistp256"
			case .ECDSA_P384:
				host_list = "ecdsa-sha2-nistp384"
			case .RSA:
				host_list = "rsa-sha2-512,rsa-sha2-256"
			}
		} else {
			host_list = HOST_KEY_ALGS_DEFAULT
		}
	}
	if e := writer_name_list_str(&w, host_list); e != .None {
		return 0, e
	}
	ciphers := t.cfg.ciphers
	if len(ciphers) == 0 {
		ciphers = CIPHERS_DEFAULT
	}
	if e := writer_name_list_str(&w, ciphers); e != .None {
		return 0, e
	}
	if e := writer_name_list_str(&w, ciphers); e != .None {
		return 0, e
	}
	macs := t.cfg.macs
	if len(macs) == 0 {
		macs = MACS_DEFAULT
	}
	if e := writer_name_list_str(&w, macs); e != .None {
		return 0, e
	}
	if e := writer_name_list_str(&w, macs); e != .None {
		return 0, e
	}
	if e := writer_name_list_str(&w, "none"); e != .None {
		return 0, e
	}
	if e := writer_name_list_str(&w, "none"); e != .None {
		return 0, e
	}
	if e := writer_name_list_str(&w, ""); e != .None {
		return 0, e
	}
	if e := writer_name_list_str(&w, ""); e != .None {
		return 0, e
	}
	if e := writer_bool(&w, false); e != .None {
		return 0, e
	}
	if e := writer_u32(&w, 0); e != .None {
		return 0, e
	}
	return writer_len(&w), .None
}

@(private, require_results)
transport_frame_packet :: proc(t: ^Transport, send_buf: []u8, payload: []u8) -> (n: int, err: Error) {
	written, ferr := packet_encrypt(&t.send_cipher, t.send_seq, payload, send_buf, t.max_packet_size)
	if ferr != .None {
		return 0, ferr
	}
	t.send_seq += 1
	return written, .None
}

@(private, require_results)
transport_send_kexinit :: proc(t: ^Transport, send_buf: []u8, initial_proposal: bool) -> (int, Error) {
	plen, perr := build_kexinit_payload(t, t.my_kexinit_buf[:], initial_proposal)
	if perr != .None {
		return 0, perr
	}
	written, ferr := transport_frame_packet(t, send_buf, t.my_kexinit_buf[:plen])
	if ferr != .None {
		return 0, ferr
	}
	t.my_kexinit_len = plen
	return written, .None
}

// transport_start writes the version banner and initial SSH_MSG_KEXINIT.
@(require_results)
transport_start :: proc(t: ^Transport, send_buf: []u8) -> (written: int, err: Error) {
	if t == nil || !t.initialized {
		return 0, .Invalid_State
	}
	if t.started {
		return 0, .Invalid_State
	}
	plen, perr := build_kexinit_payload(t, t.my_kexinit_buf[:], true)
	if perr != .None {
		return 0, perr
	}
	wire, werr := packet_wire_size(&t.send_cipher, plen, t.max_packet_size)
	if werr != .None {
		return 0, werr
	}
	banner_len := t.ident_len + 2
	if len(send_buf) < banner_len + wire {
		return 0, .Output_Too_Small
	}
	copy(send_buf[:t.ident_len], t.ident_buf[:t.ident_len])
	send_buf[t.ident_len] = '\r'
	send_buf[t.ident_len + 1] = '\n'
	pkt_n, ferr := transport_frame_packet(t, send_buf[banner_len:], t.my_kexinit_buf[:plen])
	if ferr != .None {
		return 0, ferr
	}
	t.my_kexinit_len = plen
	t.started = true
	t.phase = .Wait_Peer_Kexinit
	t.initial_done = false
	t.sent_newkeys = false
	t.recv_newkeys = false
	return banner_len + pkt_n, .None
}

// transport_write_packet frames and encrypts one complete SSH message payload
// (first byte is the message type) into send_buf.
@(require_results)
transport_write_packet :: proc(t: ^Transport, send_buf: []u8, payload: []u8) -> (written: int, err: Error) {
	if t == nil || !t.initialized {
		return 0, .Invalid_State
	}
	if !t.started {
		return 0, .Invalid_State
	}
	if len(payload) == 0 {
		return 0, .Invalid_Argument
	}
	return transport_frame_packet(t, send_buf, payload)
}

// transport_rekey starts a new key exchange on an idle established transport.
@(require_results)
transport_rekey :: proc(t: ^Transport, send_buf: []u8) -> (written: int, err: Error) {
	if t == nil || !t.initialized {
		return 0, .Invalid_State
	}
	if !t.started || !t.initial_done || t.phase != .Idle {
		return 0, .Invalid_State
	}
	t.sent_newkeys = false
	t.recv_newkeys = false
	t.skip_next_packet = false
	kex_reset(&t.kex)
	n, serr := transport_send_kexinit(t, send_buf, false)
	if serr != .None {
		return 0, serr
	}
	t.phase = .Wait_Peer_Kexinit
	return n, .None
}

// transport_feed consumes bytes from recv_buf, processes at most one
// externally visible event, and may write handshake packets into send_buf.
// consumed counts the leading recv_buf bytes consumed; Event.payload points
// into recv_buf and stays valid until the next feed call. Returned
// Need_More_Data means no event/output was produced yet (consumed bytes may
// still be nonzero, e.g. after an internal KEXINIT or version line).
@(require_results)
transport_feed :: proc(t: ^Transport, recv_buf: []u8, send_buf: []u8) -> (consumed, send_written: int, ev: Event, err: Error) {
	if t == nil || !t.initialized || !t.started {
		return 0, 0, ev, .Invalid_State
	}
	pos := 0
	for {
		if !t.peer_version_done {
			nl := -1
			for i in pos ..< len(recv_buf) {
				if recv_buf[i] == '\n' {
					nl = i
					break
				}
			}
			if nl < 0 {
				if len(recv_buf) - pos > 8192 {
					return pos, send_written, ev, .Protocol_Error
				}
				return pos, send_written, ev, .Need_More_Data
			}
			line_len := nl - pos
			if line_len > 0 && recv_buf[nl - 1] == '\r' {
				line_len -= 1
			}
			if line_len > MAX_VERSION_LINE {
				return pos, send_written, ev, .Protocol_Error
			}
			line := recv_buf[pos:pos + line_len]
			if t.role == .Client && !starts_with_ssh_any(line) {
				t.version_skipped += (nl - pos) + 1
				if t.version_skipped > 8192 {
					return pos, send_written, ev, .Protocol_Error
				}
				pos = nl + 1
				continue
			}
			if !starts_with_ssh_version(line) {
				return pos, send_written, ev, .Protocol_Error
			}
			copy(t.peer_version_buf[:line_len], line)
			t.peer_version_len = line_len
			t.peer_version_done = true
			pos = nl + 1
			continue
		}
		total, perr := packet_peek_length(&t.recv_cipher, t.recv_seq, recv_buf[pos:], t.max_packet_size)
		if perr == .Need_More_Data {
			return pos, send_written, ev, .Need_More_Data
		}
		if perr != .None {
			return pos, send_written, ev, perr
		}
		if total > len(recv_buf) - pos {
			return pos, send_written, ev, .Need_More_Data
		}
		seq_used := t.recv_seq
		if t.strict_kex && !t.initial_done && seq_used == max(u32) {
			return pos, send_written, ev, .Strict_KEX_Violation
		}
		packet := recv_buf[pos:pos + total]
		payload_offset, payload_len, derr := packet_decrypt_in_place(&t.recv_cipher, seq_used, packet, t.max_packet_size)
		if derr != .None {
			return pos, send_written, ev, derr
		}
		t.recv_seq += 1
		pos += total
		if payload_len < 1 {
			return pos, send_written, ev, .Protocol_Error
		}
		payload := packet[payload_offset:payload_offset + payload_len]
		if t.skip_next_packet {
			t.skip_next_packet = false
			continue
		}
		out_n, dev, derr2 := dispatch_packet(t, payload, seq_used, send_buf[send_written:])
		send_written += out_n
		if derr2 != .None {
			return pos, send_written, dev, derr2
		}
		if dev.kind != .None {
			return pos, send_written, dev, .None
		}
		if out_n > 0 {
			return pos, send_written, Event{kind = .Need_Flush}, .None
		}
	}
}
