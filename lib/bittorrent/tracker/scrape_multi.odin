package tracker

// Multi-hash scrape (BEP 48 for HTTP, BEP 15 for UDP): one request
// carries several info hashes and the reply maps each hash to its
// swarm counts. Single-hash behavior is unchanged (build_scrape_url,
// parse_scrape_response, udp_scrape_request, udp_parse_scrape_response).

import "onaz:bittorrent/bencode"
import "core:strings"

MAX_UDP_SCRAPE_HASHES :: 64

// Scrape_Result is one hash's counts from a multi-hash scrape.
Scrape_Result :: struct {
	info_hash: [20]u8,
	response:  Scrape_Response,
}

// build_scrape_url_multi is build_scrape_url for several hashes: each
// hash becomes its own info_hash parameter, in order.
build_scrape_url_multi :: proc(base: string, info_hashes: [][20]u8, allocator := context.allocator) -> (string, Tracker_Error) {
	if len(info_hashes) == 0 {
		return "", invalid_error("scrape requires at least one info hash")
	}
	if len(info_hashes) == 1 {
		return build_scrape_url(base, info_hashes[0], allocator)
	}
	first_url, uerr := build_scrape_url(base, info_hashes[0], allocator)
	if uerr.kind != .None {
		return "", uerr
	}
	b := strings.builder_make(allocator)
	strings.write_string(&b, first_url)
	delete(first_url, allocator)
	has_param := true
	for i in 1 ..< len(info_hashes) {
		h := info_hashes[i]
		append_binary_param(&b, "info_hash", h[:], &has_param)
	}
	return strings.to_string(b), Tracker_Error{}
}

// parse_scrape_response_multi reads every requested hash from one reply.
parse_scrape_response_multi :: proc(data: []u8, info_hashes: [][20]u8, allocator := context.allocator) -> ([]Scrape_Result, Tracker_Error) {
	if len(info_hashes) == 0 {
		return nil, invalid_error("scrape requires at least one info hash")
	}
	value, derr := decode_tracker_root(data, allocator)
	if derr.kind != .None {
		return nil, derr
	}
	defer bencode.value_destroy(value, allocator)
	dict, is_dict := bencode.value_as_dict(value)
	if !is_dict {
		return nil, invalid_error("invalid scrape dictionary")
	}
	if ferr := tracker_failure(&dict, allocator); ferr.kind != .None {
		return nil, ferr
	}
	files, has_files := bencode.dict_get_dict(&dict, "files")
	if !has_files {
		return nil, invalid_error("scrape reply has no requested info hash")
	}
	results := make([]Scrape_Result, len(info_hashes), allocator)
	for hash_value, i in info_hashes {
		h := hash_value
		hash_key := transmute(string)h[:]
		stats, has_stats := bencode.dict_get_dict(&files, hash_key)
		if !has_stats {
			delete(results, allocator)
			return nil, invalid_error("scrape reply has no requested info hash")
		}
		counts, cerr := scrape_counts(&stats)
		if cerr.kind != .None {
			delete(results, allocator)
			return nil, cerr
		}
		results[i] = Scrape_Result{info_hash = h, response = counts}
	}
	return results, Tracker_Error{}
}

// http_scrape_multi performs one live HTTP(S) multi-hash scrape. The
// returned slice is owned with allocator.
http_scrape_multi :: proc(base_url: string, info_hashes: [][20]u8, allocator := context.allocator) -> ([]Scrape_Result, Tracker_Error) {
	url, uerr := build_scrape_url_multi(base_url, info_hashes, allocator)
	if uerr.kind != .None {
		return nil, uerr
	}
	body, ferr := fetch_tracker_body(url, allocator)
	if ferr.kind != .None {
		return nil, ferr
	}
	results, perr := parse_scrape_response_multi(body, info_hashes, allocator)
	delete(body, allocator)
	return results, perr
}

// udp_scrape_request_multi builds a BEP 15 scrape request for several
// hashes: header plus one 20-byte hash per entry, in order.
udp_scrape_request_multi :: proc(connection: u64, transaction: u32, info_hashes: [][20]u8, allocator := context.allocator) -> ([]u8, Tracker_Error) {
	if len(info_hashes) == 0 || len(info_hashes) > MAX_UDP_SCRAPE_HASHES {
		return nil, invalid_error("udp scrape hash count out of range")
	}
	packet := make([]u8, 16 + 20 * len(info_hashes), allocator)
	put_u64_be(packet, 0, connection)
	put_u32_be(packet, 8, 2)
	put_u32_be(packet, 12, transaction)
	for i in 0 ..< len(info_hashes) {
		h := info_hashes[i]
		copy(packet[16 + i * 20:36 + i * 20], h[:])
	}
	return packet, Tracker_Error{}
}

// udp_parse_scrape_response_multi reads count entries (8-byte header,
// then seeders/downloaded/leechers per hash, in request order).
udp_parse_scrape_response_multi :: proc(data: []u8, count: int, allocator := context.allocator) -> ([]Scrape_Result, Tracker_Error) {
	if count <= 0 || count > MAX_UDP_SCRAPE_HASHES {
		return nil, invalid_error("udp scrape hash count out of range")
	}
	if len(data) < 8 + 20 * count {
		return nil, invalid_error("truncated udp tracker reply")
	}
	results := make([]Scrape_Result, count, allocator)
	for i in 0 ..< count {
		base := 8 + i * 20
		complete, ok1 := get_u32_be(data, base)
		downloaded, ok2 := get_u32_be(data, base + 4)
		incomplete, ok3 := get_u32_be(data, base + 8)
		if !ok1 || !ok2 || !ok3 {
			delete(results, allocator)
			return nil, invalid_error("truncated udp tracker reply")
		}
		results[i] = Scrape_Result{
			response = Scrape_Response{complete = complete, incomplete = incomplete, downloaded = downloaded},
		}
	}
	return results, Tracker_Error{}
}

// udp_scrape_multi needs the requested hashes echoed back, so results
// carry them; parse fills info_hash from the request order here.
udp_scrape_multi :: proc(client: ^Udp_Client, info_hashes: [][20]u8, allocator := context.allocator) -> ([]Scrape_Result, Tracker_Error) {
	connection, cerr := udp_client_connect(client)
	if cerr.kind != .None {
		return nil, cerr
	}
	transaction := random_word()
	request, rerr := udp_scrape_request_multi(connection, transaction, info_hashes, allocator)
	if rerr.kind != .None {
		return nil, rerr
	}
	defer delete(request, allocator)
	length, xerr := udp_exchange(client, request, transaction, 2)
	if xerr.kind != .None {
		return nil, xerr
	}
	results, perr := udp_parse_scrape_response_multi(client.buffer[:length], len(info_hashes), allocator)
	if perr.kind != .None {
		return nil, perr
	}
	for h, i in info_hashes {
		results[i].info_hash = h
	}
	return results, Tracker_Error{}
}