package dht

// BEP 42 node-ID restriction: a node's 20-byte ID is tied to its
// external IP by CRC32C (Castagnoli). The first 21 bits of the ID are
// the top 21 bits of crc32c(masked_ip | r<<5 in the first octet),
// where r is the low 3 bits of the ID's last byte; the remaining bits
// are random. Private/loopback addresses are exempt from validation
// (but still get marked secure: the BEP exempts them, libtorrent
// counts them compliant).

import "core:crypto"
import "core:net"

BEP42_V4_MASK :: [4]u8{0x03, 0x0f, 0x3f, 0xff}
BEP42_V6_MASK :: [8]u8{0x01, 0x03, 0x07, 0x0f, 0x1f, 0x3f, 0x7f, 0xff}

// bep42_crc32c is CRC-32C (reflected polynomial 0x82F63B78). The input
// is at most 8 bytes, so the bitwise form costs nothing and needs no
// table state.
bep42_crc32c :: proc(data: []u8) -> u32 {
	crc: u32 = 0xffffffff
	for b in data {
		crc ~= u32(b)
		for _ in 0 ..< 8 {
			crc = (crc >> 1) ~ (0x82f63b78 & u32(-i32(crc & 1)))
		}
	}
	return ~crc
}

bep42_masked4 :: proc(ip: net.IP4_Address, r: u8) -> [4]u8 {
	masked: [4]u8
	mask := BEP42_V4_MASK
	for i in 0 ..< 4 {
		masked[i] = ip[i] & mask[i]
	}
	masked[0] |= (r & 0x07) << 5
	return masked
}

bep42_masked6 :: proc(ip: net.IP6_Address, r: u8) -> [8]u8 {
	raw := transmute([16]u8)ip
	masked: [8]u8
	mask := BEP42_V6_MASK
	for i in 0 ..< 8 {
		masked[i] = raw[i] & mask[i]
	}
	masked[0] |= (r & 0x07) << 5
	return masked
}

// bep42_id_with_tail builds an ID for ip: rand_byte becomes the last
// byte (its low 3 bits are r, mixed into the CRC input), tail[0]'s low
// 3 bits fill ID byte 2 and tail[1..17] fill ID bytes 3..18. Tests
// pass fixed tails; bep42_generate4/6 pass fresh randomness.
bep42_id_with_tail :: proc(prefix21: u32, rand_byte: u8, tail: [17]u8) -> Node_Id {
	id: Node_Id
	id[0] = u8(prefix21 >> 24)
	id[1] = u8(prefix21 >> 16)
	id[2] = (u8(prefix21 >> 8) & 0xf8) | (tail[0] & 0x07)
	for i in 0 ..< 16 {
		id[3 + i] = tail[1 + i]
	}
	id[19] = rand_byte
	return id
}

// bep42_node_id4 builds a valid ID for an IPv4 address with the given
// random byte and tail (see bep42_id_with_tail).
bep42_node_id4 :: proc(ip: net.IP4_Address, rand_byte: u8, tail: [17]u8) -> Node_Id {
	masked := bep42_masked4(ip, rand_byte & 0x07)
	return bep42_id_with_tail(bep42_crc32c(masked[:]), rand_byte, tail)
}

// bep42_node_id6 builds a valid ID for an IPv6 address (high 64 bits),
// with the given random byte and tail.
bep42_node_id6 :: proc(ip: net.IP6_Address, rand_byte: u8, tail: [17]u8) -> Node_Id {
	masked := bep42_masked6(ip, rand_byte & 0x07)
	return bep42_id_with_tail(bep42_crc32c(masked[:]), rand_byte, tail)
}

// bep42_generate4 returns a fresh random valid ID for an IPv4 address.
bep42_generate4 :: proc(ip: net.IP4_Address) -> Node_Id {
	rand_byte: [1]u8
	tail: [17]u8
	crypto.rand_bytes(rand_byte[:])
	crypto.rand_bytes(tail[:])
	return bep42_node_id4(ip, rand_byte[0], tail)
}

// bep42_generate6 returns a fresh random valid ID for an IPv6 address.
bep42_generate6 :: proc(ip: net.IP6_Address) -> Node_Id {
	rand_byte: [1]u8
	tail: [17]u8
	crypto.rand_bytes(rand_byte[:])
	crypto.rand_bytes(tail[:])
	return bep42_node_id6(ip, rand_byte[0], tail)
}

bep42_matches :: proc(id: Node_Id, crc: u32) -> bool {
	return id[0] == u8(crc >> 24) && id[1] == u8(crc >> 16) && (id[2] & 0xf8) == (u8(crc >> 8) & 0xf8)
}

// bep42_is_private4 reports the BEP 42 exempt IPv4 blocks: 10/8,
// 172.16/12, 192.168/16, 169.254/16 and 127/8.
bep42_is_private4 :: proc "contextless" (ip: net.IP4_Address) -> bool {
	if ip[0] == 10 || ip[0] == 127 {
		return true
	}
	if ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31 {
		return true
	}
	if ip[0] == 192 && ip[1] == 168 {
		return true
	}
	if ip[0] == 169 && ip[1] == 254 {
		return true
	}
	return false
}

// bep42_is_private6 exempts loopback, link-local (fe80::/10) and
// unique-local (fc00::/7) IPv6 addresses, mirroring the IPv4 list.
bep42_is_private6 :: proc(ip: net.IP6_Address) -> bool {
	raw := transmute([16]u8)ip
	loopback := true
	for i in 0 ..< 16 {
		want: u8 = 1 if i == 15 else 0
		if raw[i] != want {
			loopback = false
			break
		}
	}
	if loopback {
		return true
	}
	if raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80 {
		return true
	}
	if (raw[0] & 0xfe) == 0xfc {
		return true
	}
	return false
}

// bep42_validate4 reports whether id is a valid BEP 42 ID for ip.
// Exempt (private/loopback) addresses always validate.
bep42_validate4 :: proc(id: Node_Id, ip: net.IP4_Address) -> bool {
	if bep42_is_private4(ip) {
		return true
	}
	masked := bep42_masked4(ip, id[19] & 0x07)
	return bep42_matches(id, bep42_crc32c(masked[:]))
}

// bep42_validate6 is bep42_validate4 for an IPv6 address.
bep42_validate6 :: proc(id: Node_Id, ip: net.IP6_Address) -> bool {
	if bep42_is_private6(ip) {
		return true
	}
	masked := bep42_masked6(ip, id[19] & 0x07)
	return bep42_matches(id, bep42_crc32c(masked[:]))
}

// contact_is_secure reports whether an IPv4 contact's ID validates
// against its address (BEP 42 compliant, or exempt). Insecure
// contacts are still stored and used; secure ones rank first.
contact_is_secure :: proc(contact: Contact) -> bool {
	return bep42_validate4(contact.id, contact.addr.ip)
}

// contact6_is_secure is contact_is_secure for IPv6 contacts.
contact6_is_secure :: proc(contact: Contact6) -> bool {
	return bep42_validate6(contact.id, contact.addr.ip)
}

// External-IP majority voting (BEP 42 bootstrapping): responses carry
// the requestor's IP in a top-level `ip` field; a single report is
// not trusted. Votes are counted per distinct reporter (by reporter
// IP, either family; the port is ignored so one host cannot multiply
// its vote by varying ports), keeping only each reporter's latest
// report. Storage is a fixed array bounded at EXT_IP_MAX_REPORTERS
// reporters; when full, the oldest reporter (least recently seen) is
// evicted. The node changes its ID only once one candidate address
// holds a strict majority of the reporters and at least
// EXT_IP_MIN_VOTES distinct reporters back it.
EXT_IP_MAX_REPORTERS :: 16
EXT_IP_MIN_VOTES :: 3

// Ext_Ip_Reporter identifies a voting reporter by IP only.
Ext_Ip_Reporter :: union {
	net.IP4_Address,
	net.IP6_Address,
}

ext_ip_reporter_of :: proc(addr: Node_Address) -> Ext_Ip_Reporter {
	switch dest in addr {
	case Address:
		return dest.ip
	case Address6:
		return dest.ip
	}
	return net.IP4_Address{0, 0, 0, 0}
}

Ext_Ip_Vote :: struct {
	reporter: Ext_Ip_Reporter,
	ip:       net.IP4_Address,
	seen_seq: u64,
}

Ext_Ip_Votes :: struct {
	entries:  [EXT_IP_MAX_REPORTERS]Ext_Ip_Vote,
	len:      int,
	next_seq: u64,
}

ext_ip_votes_observe :: proc(votes: ^Ext_Ip_Votes, reporter: Ext_Ip_Reporter, ip: net.IP4_Address) -> (best: net.IP4_Address, has_best: bool) {
	if votes == nil {
		return net.IP4_Address{}, false
	}
	votes.next_seq += 1
	index := ext_ip_vote_slot(votes, reporter)
	votes.entries[index] = Ext_Ip_Vote{reporter = reporter, ip = ip, seen_seq = votes.next_seq}
	return ext_ip_votes_best(votes)
}

// ext_ip_vote_slot returns the entry index for reporter: its
// existing slot, a free slot, or the least recently seen reporter's
// slot when the table is full (oldest evicted, never a full wipe).
ext_ip_vote_slot :: proc(votes: ^Ext_Ip_Votes, reporter: Ext_Ip_Reporter) -> int {
	for i in 0 ..< votes.len {
		if votes.entries[i].reporter == reporter {
			return i
		}
	}
	if votes.len < EXT_IP_MAX_REPORTERS {
		index := votes.len
		votes.len += 1
		return index
	}
	oldest := 0
	for i in 1 ..< votes.len {
		if votes.entries[i].seen_seq < votes.entries[oldest].seen_seq {
			oldest = i
		}
	}
	return oldest
}

// ext_ip_votes_best returns the candidate backed by a strict
// majority of distinct reporters, at least EXT_IP_MIN_VOTES of them.
ext_ip_votes_best :: proc(votes: ^Ext_Ip_Votes) -> (best: net.IP4_Address, has_best: bool) {
	best_count := 0
	for i in 0 ..< votes.len {
		candidate := votes.entries[i].ip
		count := 0
		for j in 0 ..< votes.len {
			if votes.entries[j].ip == candidate {
				count += 1
			}
		}
		if count > best_count {
			best_count = count
			best = candidate
		}
	}
	if best_count >= EXT_IP_MIN_VOTES && best_count * 2 > votes.len {
		return best, true
	}
	return net.IP4_Address{}, false
}

// node_observe_external_ip records one reporter's `ip` report (one
// vote per distinct reporter IP). On the first
// majority (or a majority change) it regenerates the node ID for the
// winning address in both routing tables and reports true.
node_observe_external_ip :: proc(node: ^Node, reporter: Node_Address, ip: net.IP4_Address) -> bool {
	if node == nil || !node.ready || ip == (net.IP4_Address{0, 0, 0, 0}) || bep42_is_private4(ip) {
		// Private/loopback reports are exempt from the restriction;
		// voting on them would churn IDs on every LAN/loopback node.
		return false
	}
	best, has_best := ext_ip_votes_observe(&node.ext_votes, ext_ip_reporter_of(reporter), ip)
	if !has_best {
		return false
	}
	if node.has_ext_ip && node.ext_ip == best {
		return false
	}
	node.ext_ip = best
	node.has_ext_ip = true
	if bep42_validate4(node.id, best) {
		return false
	}
	node.id = bep42_generate4(best)
	node.table.own = node.id
	if node.has_table6 {
		node.table6.own = node.id
	}
	return true
}

// node_external_ip returns the majority-voted external IPv4 address.
node_external_ip :: proc(node: ^Node) -> (ip: net.IP4_Address, ok: bool) {
	if node == nil || !node.has_ext_ip {
		return net.IP4_Address{}, false
	}
	return node.ext_ip, true
}
