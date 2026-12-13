package http

import "base:runtime"
import "core:crypto/cert_store"
import "core:crypto/tls"
import "core:net"
import "core:sync"
import "core:time"
import "onaz:net/dial"
import "onaz:crypto/tls12"

// TLS 1.2 fallback: when core:crypto/tls (TLS 1.3) is refused with a
// version error, dial reconnects on a fresh TCP connection and runs
// onaz:crypto/tls12 instead. Hosts that needed the fallback are remembered
// for the life of the process (bounded map below) so later dials
// skip the doomed 1.3 attempt. Certificate failures never fall back.

// TLS12_HOSTS_MAX caps the remembered-host map; at the cap new hosts
// are not inserted (that dial still falls back, it just is not
// remembered).
TLS12_HOSTS_MAX :: 256

tls12_hosts_mu: sync.Mutex
tls12_hosts: map[string]struct{}
tls12_hosts_init: bool
tls12_hosts_alloc: runtime.Allocator

// tls12_heap_alloc returns the process-lifetime allocator for the
// host map and its keys (malloc-backed, bypassing the caller's
// context allocator so tracking-allocator tests do not report the
// intentionally never-freed map). Call only under tls12_hosts_mu.
tls12_heap_alloc :: proc() -> runtime.Allocator {
	if tls12_hosts_alloc.procedure == nil {
		tls12_hosts_alloc = runtime.heap_allocator()
	}
	return tls12_hosts_alloc
}

// root_store_override is the process-wide default store, consulted
// only when a dial passes no per-connection store (Dial_Options.
// tls_root_store); nil means the operating system's roots. Production
// code should prefer the per-connection option; this setter remains
// for existing callers and the package tests, which install a store
// holding their loopback certificate.
root_store_override_mu: sync.Mutex
root_store_override: ^cert_store.Store

tls_root_store :: proc() -> ^cert_store.Store {
	sync.lock(&root_store_override_mu)
	defer sync.unlock(&root_store_override_mu)
	return root_store_override
}

set_tls_root_store :: proc(store: ^cert_store.Store) {
	sync.lock(&root_store_override_mu)
	root_store_override = store
	sync.unlock(&root_store_override_mu)
}

// tls12_host_key canonicalizes host:port (lowercased host) into an
// owned string allocated with alloc; caller owns it.
tls12_host_key :: proc(host: string, port: int, alloc: runtime.Allocator) -> (string, Error) {
	digits: [20]byte
	n_digits := 0
	value := u64(port)
	if value == 0 {
		digits[0] = '0'
		n_digits = 1
	} else {
		for value > 0 {
			digits[n_digits] = byte('0' + value % 10)
			n_digits += 1
			value /= 10
		}
	}
	total := len(host) + 1 + n_digits
	buf, berr := make([]byte, total, alloc)
	if berr != nil {
		return "", berr
	}
	for i in 0 ..< len(host) {
		buf[i] = lower_byte(host[i])
	}
	buf[len(host)] = ':'
	for i in 0 ..< n_digits {
		buf[len(host) + 1 + i] = digits[n_digits - 1 - i]
	}
	return transmute(string)buf, nil
}

// host_needs_tls12 reports whether a previous dial to host:port fell
// back to TLS 1.2. The map and its keys live for the process life
// (allocated with the default allocator, never freed); the mutex
// guards concurrent dials from engine connection threads.
host_needs_tls12 :: proc(host: string, port: int) -> bool {
	sync.lock(&tls12_hosts_mu)
	defer sync.unlock(&tls12_hosts_mu)
	key, kerr := tls12_host_key(host, port, tls12_heap_alloc())
	if kerr != nil {
		return false
	}
	defer delete(key, tls12_heap_alloc())
	if !tls12_hosts_init {
		return false
	}
	_, ok := tls12_hosts[key]
	return ok
}

// remember_tls12_host records host:port as TLS 1.2-only. Bounded by
// TLS12_HOSTS_MAX; at the cap (or on allocation failure) the host is
// silently not remembered.
remember_tls12_host :: proc(host: string, port: int) {
	sync.lock(&tls12_hosts_mu)
	defer sync.unlock(&tls12_hosts_mu)
	key, kerr := tls12_host_key(host, port, tls12_heap_alloc())
	if kerr != nil {
		return
	}
	if !tls12_hosts_init {
		tls12_hosts = make(map[string]struct{}, tls12_heap_alloc())
		tls12_hosts_init = true
	}
	if _, exists := tls12_hosts[key]; exists {
		delete(key, tls12_heap_alloc())
		return
	}
	if len(tls12_hosts) >= TLS12_HOSTS_MAX {
		delete(key, tls12_heap_alloc())
		return
	}
	if _, ierr := map_insert(&tls12_hosts, key, struct{}{}); ierr != nil {
		delete(key, tls12_heap_alloc())
	}
}

// tls13_is_version_refusal reports whether err (an http.Error from a
// failed TLS 1.3 handshake) is a version refusal worth a TLS 1.2
// retry: protocol_version or handshake_failure alerts, an
// inappropriate_fallback alert, or the stdlib rejecting a ServerHello
// that negotiated 1.2 (illegal_parameter for the missing 1.3
// extensions, unsupported_extension for 1.2-era extensions in the
// ServerHello; and unexpected_message, which is how this stdlib
// surfaces a fatal alert received instead of a ServerHello (the
// raw-record type mismatch, alert description lost) — verified
// against local alert servers. Certificate, decryption, decode and
// transport
// failures are never version refusals.
tls13_is_version_refusal :: proc "contextless" (err: Error) -> bool {
	#partial switch e in err {
	case tls.Error:
		#partial switch pe in e {
		case tls.Protocol_Error:
			#partial switch pe {
		case .Protocol_Version, .Handshake_Failure, .Illegal_Parameter,
		     .Inappropriate_Fallback, .Unsupported_Extension, .Unexpected_Message:
			return true
		}
		}
	}
	return false
}

map_tls12_protocol_error :: proc "contextless" (e: tls12.Protocol_Error) -> tls.Protocol_Error {
	switch e {
	case .None, .General_Error:
		return .General_Error
	case .Close_Notify:
		return .Close_Notify
	case .Unexpected_Message:
		return .Unexpected_Message
	case .Bad_Record_Mac:
		return .Bad_Record_Mac
	case .Record_Overflow:
		return .Record_Overflow
	case .Handshake_Failure:
		return .Handshake_Failure
	case .Bad_Certificate:
		return .Bad_Certificate
	case .Unsupported_Certificate:
		return .Unsupported_Certificate
	case .Certificate_Expired:
		return .Certificate_Expired
	case .Unknown_Ca:
		return .Unknown_Ca
	case .Certificate_Unknown:
		return .Certificate_Unknown
	case .Illegal_Parameter:
		return .Illegal_Parameter
	case .Decode_Error:
		return .Decode_Error
	case .Decrypt_Error:
		return .Decrypt_Error
	case .Protocol_Version:
		return .Protocol_Version
	case .Insufficient_Security:
		return .Insufficient_Security
	case .Internal_Error:
		return .Internal_Error
	case .Missing_Extension:
		return .Missing_Extension
	case .Unsupported_Extension:
		return .Unsupported_Extension
	case .No_Renegotiation:
		return .General_Error
	}
	return .General_Error
}

// wrap_tls12_error folds a tls12.Error into http.Error's existing
// variants (the union is unchanged for engine/service consumers):
// protocol errors become the matching tls.Protocol_Error, general
// errors map to the closest tls.General_Error (Bad_State and
// Unsupported_Suite stay http errors), transport and allocator
// errors pass through as their variants.
wrap_tls12_error :: proc "contextless" (err: tls12.Error) -> Error {
	if err == nil {
		return nil
	}
	#partial switch e in err {
	case tls12.Protocol_Error:
		return wrap_tls_error(tls.Error(map_tls12_protocol_error(e)))
	case tls12.General_Error:
		switch e {
		case .None:
			return nil
		case .Invalid_Hostname:
			return wrap_tls_error(tls.Error(tls.General_Error.Invalid_SNI_Hostname))
		case .Key_Generation_Failed:
			return wrap_tls_error(tls.Error(tls.General_Error.Failed_Key_Share_Generation))
		case .Bad_State, .Unsupported_Suite:
			return Http_Error.Bad_State
		}
		return Http_Error.Bad_State
	case net.TCP_Recv_Error:
		return wrap_tls_error(tls.Error(e))
	case net.TCP_Send_Error:
		return wrap_tls_error(tls.Error(e))
	case runtime.Allocator_Error:
		return e
	}
	return Http_Error.Bad_State
}

tls12_error_is_timeout :: proc "contextless" (terr: tls12.Error) -> bool {
	#partial switch e in terr {
	case net.TCP_Recv_Error:
		return e == .Timeout || e == .Would_Block
	case net.TCP_Send_Error:
		return e == .Timeout || e == .Would_Block
	case:
		return false
	}
}

// connect_timed makes one timed TCP connection and applies the
// given read/write socket windows, closing the socket on failure.
connect_timed :: proc(endpoint: net.Endpoint, timeout: time.Duration, read_timeout: time.Duration, write_timeout: time.Duration) -> (net.TCP_Socket, Error) {
	tcp, derr := dial.dial_tcp_timed(endpoint, timeout)
	if derr != .None {
		return {}, map_dial_error(derr)
	}
	if terr := apply_socket_timeouts(tcp, read_timeout, write_timeout); terr != nil {
		net.close(tcp)
		return {}, terr
	}
	return tcp, nil
}

// handshake13_into_conn runs the TLS 1.3 handshake into conn's union
// slot. On failure the caller owns closing tcp.
handshake13_into_conn :: proc(conn: ^Conn, tcp: net.TCP_Socket, host: string, store: ^cert_store.Store, allocator: runtime.Allocator) -> Error {
	conn.sock = tls.Socket{}
	alpn := []tls.Alpn_Protocols{.Http_1_1}
	effective_store := store
	if effective_store == nil {
		effective_store = tls_root_store()
	}
	switch &s in conn.sock {
	case tls.Socket:
		herr := tls.client_handshake(&s, tcp, host, effective_store, alpn, false, nil, allocator)
		if herr != nil {
			return wrap_tls_error(herr)
		}
	case tls12.Socket, nil:
		return Http_Error.Bad_State
	}
	return nil
}

// handshake12_into_conn runs the TLS 1.2 handshake into conn's union
// slot. On failure the caller owns closing tcp (tls12 does not close
// it on handshake error).
handshake12_into_conn :: proc(conn: ^Conn, tcp: net.TCP_Socket, host: string, store: ^cert_store.Store, allocator: runtime.Allocator) -> Error {
	conn.sock = tls12.Socket{}
	effective_store := store
	if effective_store == nil {
		effective_store = tls_root_store()
	}
	switch &s in conn.sock {
	case tls12.Socket:
		herr := tls12.client_handshake(&s, tcp, host, effective_store, allocator)
		if herr != nil {
			return wrap_tls12_error(herr)
		}
	case tls.Socket, nil:
		return Http_Error.Bad_State
	}
	return nil
}

// dial_fail closes tcp, frees origin, zeroes conn^ and returns err.
dial_fail :: proc(conn: ^Conn, tcp: net.TCP_Socket, origin: string, allocator: runtime.Allocator, err: Error) -> Error {
	if tcp != {} {
		net.close(tcp)
	}
	if len(origin) > 0 {
		delete(origin, allocator)
	}
	conn^ = Conn{}
	return err
}

atomic_counter_never :: 0
