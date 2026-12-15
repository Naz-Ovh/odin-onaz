# onaz:net/dns

A DNS resolver core that does no I/O, plus a small blocking resolver for
simple callers. Event loops drive the allocation-free state machine
themselves: they send the packets from `query_next_send`, feed UDP/TCP
replies to `query_on_reply`, and call `query_on_timeout` at the returned
deadline. Nothing here calls `getaddrinfo`, and the core performs no
socket or file access.

The wire codec implements RFC 1035 messages, RFC 3596 AAAA records, RFC 6891
EDNS0 queries, compression pointers with loop/bounds protection, CNAME chains,
TTLs, rcodes and the TC flag. Queries get random IDs from `core:crypto` and
advertise a 1232-byte EDNS0 UDP payload size. Configuration reads
`/etc/resolv.conf` (nameserver, search/domain, options ndots/timeout/attempts)
and `/etc/hosts` on Linux and macOS; on Windows DNS servers come from
`GetAdaptersAddresses` and hosts from
`%SystemRoot%\System32\drivers\etc\hosts`. Platform code lives in
`config_linux.odin`, `config_darwin.odin` and `config_windows.odin`.

## High-level API

- `resolve(host, allocator) -> ([]net.Address, Error)` — blocking resolver
  over `core:net` UDP/TCP. IP literals and hosts-file entries short-circuit the
  network. Drives the state machine (A and AAAA in parallel, search list and
  ndots, retries across servers, TCP fallback on TC) and returns addresses
  interleaved IPv6-first for Happy Eyeballs (RFC 8305 / RFC 6724 simplified).
  Free the result with `delete(addrs, allocator)`.
- `load_config(allocator) -> (Config, Error)` and
  `load_hosts(allocator) -> ([]Hosts_Entry, Error)` — system configuration.
- `parse_resolv_conf(text, allocator) -> (Config, Error)` —
  `parse_hosts(text, allocator) -> ([]Hosts_Entry, Error)` — portable parsers.
  Release owned results with `config_destroy` / `hosts_destroy`.

```odin
import "onaz:net/dns"

addrs, err := dns.resolve("example.com")
if err == .None {
	defer delete(addrs)
	for addr in addrs {
		// attach a port and feed dial_endpoints from onaz:net/dial
		_ = addr
	}
}
```

## Low-level API

### State machine (no I/O, no allocation)

- `query_begin(q, name, family_mask, conf) -> Query` — initializes `q` and
  returns it. `q` borrows `name`, `conf`, and its search slice; `Query` has a
  valid zero value. `Family_Mask` is a bit set of `.IP4`/`.IP6`
  (`FAMILY_IP4`, `FAMILY_IP6`, `FAMILY_BOTH`).
- `query_next_send(q) -> (server, packet, transport, deadline)` — returns the
  next packet to send; `packet == nil` means nothing to send right now. The
  packet buffer is reused on the next call. `transport` is `.UDP` or `.TCP`;
  TCP uses RFC 1035 two-byte length framing around `packet`.
- `query_on_reply(q, bytes) -> (Status, Answer)` — validates the reply ID and
  question, handles A/AAAA/CNAME chains, NXDOMAIN/SERVFAIL retries and TC
  fallback to TCP. Mismatched or malformed packets are ignored and return
  `.Pending`. `Status` is `Pending`, `Answered`, `NotFound`, or `Failed`.
- `query_on_timeout(q) -> Status` — expires all currently awaiting sends (call
  it at the returned deadline) and advances to the next server/attempt.
- `query_status`, `query_error`, `query_answer` — inspect state.
- `Answer` holds borrowed `records` (`Answer_Record{address, ttl}`) and
  `min_ttl`, valid until the Query is reused or destroyed.

### Codec and configuration

- `random_transaction_id()`, `encode_query(dst, id, name, qtype, edns_udp_size)`,
  `build_query(name, qtype, allocator)` — query construction.
- `parse_header(data)`, `parse_message(data, out)`, `decode_name(packet, offset, out)`
  — response decoding into fixed storage (`Parsed_Message`, `Parsed_Record`),
  compression loop/bounds checks, accessors `message_question_name`,
  `message_record_name`, `message_record_target`.
- `response_matches(msg, id, name, qtype)` and
  `response_matches_raw(data, header, id, name, qtype)`.
- `order_addresses(addresses, allocator)` and `interleave_families` — Happy
  Eyeballs ordering helper.
- `resolve_with_config(host, conf, allocator)` — the blocking resolver with a
  caller-supplied Config.
- `hosts_lookup(entries, host, family_mask, allocator)`,
  `config_destroy`, `hosts_destroy`.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | Public enums, errors, records, Config, Query-facing types |
| `codec.odin` | RFC 1035/3596/6891 query encoder and response parser |
| `resolv.odin` | Portable resolv.conf and hosts parsers, hosts lookup |
| `config_linux.odin`, `config_darwin.odin` | /etc/resolv.conf and /etc/hosts |
| `config_windows.odin` | GetAdaptersAddresses DNS servers and Windows hosts |
| `state.odin` | I/O-free resolver state machine (parallel A/AAAA, search/ndots, failover, TC) |
| `resolve.odin` | Blocking core:net resolver and Happy Eyeballs ordering |
| `*_test.odin` | Offline codec, parser, state-machine and loopback resolver tests |
| `live_test.odin` | Optional live test behind `-define:DNS_LIVE=true` |
| `example/main.odin` | High-level resolve and low-level state machine demo |

## Tests

`odin test net/dns -collection:onaz=.` runs offline tests: captured-style
A/AAAA/CNAME-chain/NXDOMAIN/SERVFAIL/TC packets, compression pointers, pointer
loops, out-of-bounds lengths, resolv.conf/hosts parsing, state-machine timeout
and server failover, search/ndots, truncation fallback, and a loopback UDP DNS
server driven by the blocking resolver. Set `-define:DNS_LIVE=true` to enable
the optional live query for `example.com`. Tests use the tracking allocator
and expect zero leaks.

## Credits

Protocol behavior follows RFC 1035, RFC 3596, RFC 6891, RFC 8305 and the
simplified RFC 6724 ordering rule, plus resolv.conf(5) and hosts(5). Ideas for
the resolver state-machine layout and Happy Eyeballs ordering were informed by
resolv.conf/glibc behavior and the sibling `onaz:net/dial` race loop; no
upstream source code was copied. Odin's `core:net` provided the UDP/TCP socket
API conventions.
