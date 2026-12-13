# onaz:bittorrent/dht

BEP-5 BitTorrent Kademlia DHT in pure Odin: KRPC bencoded wire codec
(over `onaz:bittorrent/bencode`), a 20-byte XOR-distance routing table with
k-buckets (K = 8), a rotating-secret token manager, a bounded peer
store, and a synchronous iterative `get_peers`/`announce_peer` lookup
driver over a `core:net` UDP socket. IPv4 only.

Ported from the Rust `crates/fdm-dht` crate. Differences: the async
task/handle channels, persistence file, rate limiter and public
bootstrap DNS are not ported — callers supply seed contacts, set the
query timeout, and drive nodes synchronously (a peer node can run
`node_run_loop` on its own thread).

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

Tokens are the Rust crate's 40-byte HMAC-SHA256 tokens (8-byte BE
issue-seconds + 32-byte tag over seconds||ip), rotating every 300 s,
valid for 600 s — not the classic BEP-5 SHA-1(ip || secret) tokens;
tokens only need to round-trip through the issuing node.

## Files

- `krpc.odin` — query/response/error codec, compact 26-byte node and
  6-byte peer address forms, strict length/type bounds.
- `routing.odin` — XOR distance, bucket index, split-on-own-path
  buckets, Good/Questionable/Bad health, replacement cache, refresh.
- `token.odin` — 3-slot rotating secrets, allocation-free verify.
- `store.odin` — announced peers per info-hash (20 min TTL, bounded).
- `lookup.odin` / `driver.odin` — candidate search state and the
  alpha-3, 64-query-budget driver with its announce phase.
- `node.odin` — UDP socket ownership, query answering (ping,
  find_node, get_peers with token issue, announce_peer with token
  check, error 203/204), response validation against pending RPCs.