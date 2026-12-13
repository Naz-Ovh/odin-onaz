# onaz:bittorrent/dht

BEP-5 (and BEP-32 IPv6) BitTorrent Kademlia DHT in pure Odin: KRPC
bencoded wire codec (over `onaz:bittorrent/bencode`), 20-byte
XOR-distance routing tables with k-buckets (K = 8) per address family,
a rotating-secret token manager, bounded peer stores, and synchronous
iterative `get_peers`/`announce_peer` lookup drivers over `core:net`
UDP sockets. Dual-stack when enabled: IPv4 always, IPv6 via
`node_init_with_options`.

Ported from the Rust `crates/fdm-dht` crate. Differences: the async
task/handle channels are replaced by synchronous drivers (a peer node
runs `node_run_loop` on its own thread; lookups run on the caller
thread and pump the same sockets). Bootstrap, persistence and rate
limiting are implemented here as library calls (below); the caller
still owns DNS policy (or uses the default `core:net` resolver),
disk IO and crash-safe writes.

## Use

```odin
import dht "onaz:bittorrent/dht"
import "core:time"

node := new(dht.Node)
defer free(node)
bound, ok := dht.node_init(node, my_id, dht.loopback_address(0), 3 * time.Second)
defer dht.node_close(node)

// One validated round-trip.
ok = dht.node_ping(node, seed_contact, 3 * time.Second)

// Iterative search, then announce to token holders.
ack, ok := dht.node_announce(node, info_hash, 6881, seeds, 30 * time.Second)
peers: []dht.Address
ok = dht.node_get_peers(node, info_hash, seeds, 30 * time.Second, &peers)
defer delete(peers, node.allocator)
```

Dual-stack, bootstrap, persistence and rate limits:

```odin
opts := dht.Node_Options{
	bind4 = dht.loopback_address(0), bind6 = dht.loopback_address6(0),
	enable_ipv6 = true, query_timeout = 3 * time.Second,
	rate = dht.Rate_Config{outgoing_per_sec = 20, incoming_per_sec = 8},
}
bound4, bound6, ok := dht.node_init_with_options(node, my_id, opts)

// Resolve router.bittorrent.com:6881 etc. (or opts.resolver with a
// fake for tests), probe with find_node, then iterate to min_good.
found, reached := dht.node_bootstrap(node, dht.Bootstrap_Options{min_good = 8})

// Versioned bencode snapshot of id + good nodes (disk IO is yours;
// write crash-safely with write-temp-then-rename).
state, cap_ok := dht.node_capture_state(node, 200, 200) // free with state_destroy
blob, enc_ok := dht.state_encode(state)
loaded, dec_ok := dht.state_decode(blob) // corrupt blobs are rejected
dht.node_restore_state(node, loaded) // contacts enter Questionable
```

Existing IPv4 procs keep their signatures. IPv6 client procs mirror
them with a `6` suffix (`node_ping6`, `node_find_node6`,
`node_get_peers6`, `node_announce6`, `node_find_node6_ex` for an
explicit `want` list). Responses decode into `Response_Data` fields
`nodes6`/`peers6`/`want_*`; `values` accepts 6-byte IPv4 and
18-byte IPv6 peers, other lengths reject the packet.

Tokens are the Rust crate's 40-byte HMAC-SHA256 tokens (8-byte BE
issue-seconds + 32-byte tag over seconds||ip), rotating every 300 s,
valid for 600 s — not the classic BEP-5 SHA-1(ip || secret) tokens;
tokens only need to round-trip through the issuing node. IPv6 tokens
use seconds||ip6 (24-byte message); the scheme is otherwise unchanged.

Rate limiting is off unless configured: `Rate_Config` zero values
mean unlimited. Outgoing queries share one global token bucket;
answered incoming queries are limited per source IP. Buckets are
fixed-size (256 sources, round-robin eviction) with no allocation
per packet. `burst <= 0` means burst equals the per-second rate.

## Files

- `krpc.odin` / `krpc6.odin` — query/response/error codec, compact
  26-byte node, 6-byte peer, 38-byte `nodes6` contact and 18-byte
  IPv6 peer forms, BEP 32 `want` lists, strict length/type bounds.
- `routing.odin` / `routing6.odin` — XOR distance, bucket index,
  split-on-own-path buckets, Good/Questionable/Bad health,
  replacement cache, refresh (IPv4 and IPv6 tables).
- `token.odin` — 3-slot rotating secrets, allocation-free verify
  (IPv4 and IPv6 token issue/verify).
- `store.odin` / `store6.odin` — announced peers per info-hash
  (20 min TTL, bounded), per family.
- `lookup.odin` / `driver.odin` — IPv4 candidate search state and
  the alpha-3, 64-query-budget driver with its announce phase.
- `driver6.odin` — IPv6 pending RPCs and the sequential iterative
  search behind `node_find_closest6`/`node_get_peers6`/`node_announce6`.
- `node.odin` — UDP socket ownership (one or two sockets), query
  answering with `want` filtering (ping, find_node, get_peers with
  token issue, announce_peer with token check, error 203/204),
  response validation against pending RPCs.
- `bootstrap.odin` — endpoint resolution (`core:net` or caller
  resolver), find_node probing of unknown-id seeds, iteration to
  `min_good` Good nodes across both tables.
- `persist.odin` — versioned bencode state blob (`v`, `id`, `n4`,
  `n6`); decode validates version, lengths, counts, addresses,
  duplicates and self-references; capture/restore for nodes.
- `ratelimit.odin` — token buckets for outgoing queries and
  per-source-IP answered incoming queries; fixed-size, no heap
  allocation per packet.

Tests are loopback-only (fake bootstrap resolver, in-process nodes).
A live-network bootstrap test is opt-in behind
`-define:LIVE_BOOTSTRAP_TEST=true` and is compiled out by default.
