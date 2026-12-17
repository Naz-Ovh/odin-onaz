# onaz:bittorrent/tracker

Tracker announce/scrape for HTTP(S) (BEP 3/23/48) and UDP (BEP 15), plus
a pure-state-machine tracker manager (BEP 12 tiers). Live I/O goes
through `onaz:net/http` and `core:net` UDP sockets in this package;
parsing/codecs are offline-testable.

## Files

| file | contents |
| --- | --- |
| `types.odin` | Shared vocabulary: `Announce_Request`/`Announce_Response`, `Scrape_Response`, `Peer_Addr`, `Announce_Event`, `Tracker_Error`. |
| `http_tracker.odin` | HTTP announce/scrape URL building and reply parsing (compact and dict peers, peers6, tracker id). |
| `http_fetch.odin` | Live fetch: redirects (max 5), 1 MiB cap, DNS-named peer resolution. |
| `udp_tracker.odin` | BEP 15 connect/announce/scrape wire codecs and the blocking UDP client (connection-id cache, doubling retries). |
| `scrape_multi.odin` | Multi-hash scrape for HTTP and UDP: `build_scrape_url_multi`, `parse_scrape_response_multi`, `http_scrape_multi`, `udp_scrape_request_multi`, `udp_parse_scrape_response_multi`, `udp_scrape_multi` -> `[]Scrape_Result`. |
| `live.odin` | Public wrappers (`tracker_http_announce`, `tracker_udp_announce`, `tracker_http_scrape`, `tracker_udp_scrape`) over the internal procs; the manager is driven with these from outside the package. |
| `manager.odin` | `Tracker_Manager`: BEP 12 tiers shuffled once at init, failover in tier order, winner promoted to its tier front. |

## Manager usage

The manager does no I/O, threading or sleeping. The caller drives it
with its own clock in seconds:

```odin
for {
	action := tracker_manager_next_action(&m, now_secs)
	if action.kind == .None { break }
	resp, err := tracker_http_announce(action.url, req, key, action.tracker_id)
	if err.kind == .None {
		tracker_manager_on_success(&m, resp, now_secs)
		announce_response_destroy(&resp)
	} else {
		tracker_manager_on_failure(&m, now_secs)
		tracker_error_destroy(&err)
	}
}
```

Scheduling: success reschedules at `max(interval, min interval)`;
failure reschedules with bounded exponential backoff
(`tracker_manager_backoff_secs`: 60s doubling, up to 59s jitter, 3600s
cap), never before a retained min interval. Events: each tracker's
first announce is `Started` until it succeeds, periodic announces have
no event, `tracker_manager_mark_completed` queues one urgent
`Completed` (to the last successful tracker), and
`tracker_manager_shutdown` queues `Stopped` for every contacted
tracker (best effort; failed stopped announces are dropped).
`tracker_manager_next_due` gives the next scheduled time for timers.

URLs are cleaned at init (trimmed, http/https/udp only, deduplicated,
max 200 trackers). Times are caller-supplied monotonic seconds; pass
the same clock to every call.