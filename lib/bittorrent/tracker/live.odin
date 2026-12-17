package tracker

// Public live wrappers over the package-private announce/scrape procs,
// so callers outside this package can drive Tracker_Manager actions.
// UDP wrappers open a client for the call, announce/scrape, and close
// it; each call pays a socket setup.

// tracker_http_announce performs one HTTP(S) announce.
@(require_results)
tracker_http_announce :: proc(base_url: string, req: Announce_Request, key: u32, tracker_id: []u8, allocator := context.allocator) -> (Announce_Response, Tracker_Error) {
	return http_announce(base_url, req, key, tracker_id, allocator)
}

// tracker_udp_announce performs one UDP announce (connect + announce).
@(require_results)
tracker_udp_announce :: proc(base_url: string, req: Announce_Request, key: u32, allocator := context.allocator) -> (Announce_Response, Tracker_Error) {
	client, cerr := udp_client_open(base_url, UDP_MAX_ATTEMPTS, allocator)
	if cerr.kind != .None {
		return {}, cerr
	}
	defer udp_client_destroy(&client, allocator)
	return udp_announce(&client, req, key, allocator)
}

// tracker_http_scrape performs one HTTP(S) single-hash scrape.
@(require_results)
tracker_http_scrape :: proc(base_url: string, info_hash: [20]u8, allocator := context.allocator) -> (Scrape_Response, Tracker_Error) {
	return http_scrape(base_url, info_hash, allocator)
}

// tracker_udp_scrape performs one UDP single-hash scrape.
@(require_results)
tracker_udp_scrape :: proc(base_url: string, info_hash: [20]u8, allocator := context.allocator) -> (Scrape_Response, Tracker_Error) {
	client, cerr := udp_client_open(base_url, UDP_MAX_ATTEMPTS, allocator)
	if cerr.kind != .None {
		return {}, cerr
	}
	defer udp_client_destroy(&client, allocator)
	return udp_scrape(&client, info_hash)
}