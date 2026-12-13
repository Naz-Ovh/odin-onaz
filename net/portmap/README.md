# onaz:net/portmap

Router port mapping for torrent listening ports: PCP (RFC 6887),
NAT-PMP (RFC 6886) and UPnP IGD (SSDP + SOAP), over core:net UDP
and onaz:net/http. This is the Odin port of the Rust fdm-portmap
crate: same wire codecs, same client behaviour (three attempts with
doubling waits, PCP retry jitter, granted-lease validation) and
the same router-visible error strings. On top of the Rust shape it
adds OS default-gateway discovery, a pure lease-renewal scheduler,
and IPv6: PCP against IPv6 gateways and IGDv2 AddAnyPortMapping.

Import it as import "onaz:net/portmap" with
-collection:onaz=<repo>/packages. FDM does not import this package
yet; callers pass a discovered gateway to the clients below.

## Gateway discovery

- discover_gateways(allocator) -> (Gateway_Info, Portmap_Error)
  -- read the OS routing table (never a subprocess) and return the
  lowest-metric default gateway per family: Gateway_Info{ipv4,
  has_ipv4, ipv4_metric, ipv6, has_ipv6, ipv6_metric}. An error is
  returned only when neither family has a default route (or the
  table cannot be read). The buffer allocator is released before
  returning; nothing is retained.
- discover_gateway_ipv4(allocator) -> (net.IP4_Address, Portmap_Error)
  -- the IPv4-only convenience, with the Rust crate's
  "No IPv4 default gateway" error when IPv4 has no default route.

Platform files, selected at compile time (never runtime checks):

- gateway_linux.odin -- /proc/net/route and /proc/net/ipv6_route,
  bounded at 1 MiB; lowest metric wins, malformed lines skipped.
  The parsers themselves (parse_linux_ipv4_route,
  parse_linux_ipv6_route) are portable and allocation-free in
  gateway.odin so fixtures test them on every OS.
- gateway_windows.odin -- GetIpForwardTable2 (iphlpapi): size
  query first, table bounded at 1 MiB and re-queried when it
  changes under the reader, lowest Metric per family among
  zero-prefix-length non-loopback rows.
- gateway_darwin.odin -- sysctl CTL_NET/PF_ROUTE NET_RT_DUMP.
  The dump walk accepts both rt_msghdr layouts (80/92-byte
  headers) and both sockaddr padding units (4/8), keeping the
  first layout that walks the whole buffer cleanly; rt_msghdr
  carries no metric, so the first UP+GATEWAY default per family
  wins.
- gateway_fallback.odin -- every other OS: returns
  "gateway discovery is not implemented on this OS".

## Clients (existing API, unchanged)

- udp_client_open(router, method, local_ip, allocator) and
  udp_client_map / udp_client_address -- bound UDP socket to an
  IPv4 PCP/NAT-PMP router (router is usually gateway:5351).
- udp_client_open_ipv6(router, local_ip, allocator) -- same for
  PCP against an IPv6 gateway (NAT-PMP has no IPv6 form). The
  PCP request carries the IPv6 client address verbatim
  (pcp_request_ipv6); IPv4 requests keep the IPv6-mapped form.
- upnp_discover(gateway, allocator), upnp_client_map,
  upnp_client_refresh_address -- SSDP/SOAP IGD client. A client
  built by hand may set has_local_ipv6/local_ip6 (and optionally
  has_external_ipv6/external_ip6) to use an IPv6 internal client.
- map_both / close_mapping over the Mapper union create and
  delete the TCP+UDP pair, with rollback on partial failure.

## IGDv2

- upnp_service_supports_any(service_type) -- true for version-2
  WAN services (WANIPConnection:2, WANPPPConnection:2).
- upnp_mapping_action_for(service_type, ...) -- chooses
  AddAnyPortMapping for creations on v2 services (external port
  may be 0; the router assigns it and upnp_client_map reads
  NewExternalPort back into the lease), AddPortMapping otherwise,
  DeletePortMapping for a zero lifetime. upnp_mapping_action
  keeps its IPv4 signature and behaviour.
- upnp_client_get_specific_mapping(client, transport,
  external_port, allocator) -- GetSpecificPortMappingEntry:
  reads back the entry the router holds for an external port so
  callers can verify a mapping. Returns Upnp_Specific_Mapping
  (internal client/port, enabled, description, lease duration);
  free the description with upnp_specific_mapping_destroy. The
  pure builder/parser are upnp_specific_mapping_action and
  parse_upnp_specific_mapping_response.

## Renewal scheduler

renewal.odin is pure: no threads, no sleeping, no clock reads.
The caller passes time.Time values in and drains events out.

- renewal_init(&sched, allocator, seed) -- zero value also works
  (context allocator, fixed default seed). Equal seeds give
  equal schedules; seed from crypto randomness in production.
- renewal_track(&sched, id, transport, internal_port, external,
  lease_seconds, now) -- start tracking one granted lease
  (lease must be inside the router-grant bounds). Renewal comes
  due at half the lease plus uniform jitter within
  +/-RENEWAL_JITTER_PERCENT (10%) of the half.
- renewal_poll(&sched, now, out_events) -> (count, err) -- queue
  Renew_Due once per renew/retry instant, Lost once when a lease
  expires unrenewed, and any External_Changed queued by a
  successful renewal. Events that do not fit stay queued.
- renewal_record_success(&sched, id, now, lease, new_external)
  -- fold in a granted renewal: new expiry and renew time,
  failure count reset; returns the old endpoint and whether the
  external address changed (an External_Changed event is queued
  for the next poll when it did).
- renewal_record_failure(&sched, id, now) -> (next_retry,
  scheduled, err) -- retry after RENEWAL_BACKOFF_BASE (1s)
  doubling per failure, capped at RENEWAL_BACKOFF_MAX (60s);
  nothing is scheduled once the lease has expired, and the
  mapping is reported Lost instead.
- renewal_next_deadline / renewal_entry / renewal_is_lost /
  renewal_remove -- caller conveniences. renewal_destroy frees
  the scheduler storage.

A typical caller loop: poll with time.now(); for each Renew_Due
re-map through the client, then record success or failure;
sleep (its own timer) until renewal_next_deadline.

## Errors

Portmap_Error kinds: None, Invalid, Malformed, Timeout, Router,
Http, Network, Out_Of_Memory. Router/HTTP messages that quote
router text are owned; free with portmap_error_destroy. Messages
observable from the Rust crate are unchanged.

## Tests

odin test net/portmap covers the wire codecs (loopback fake
PCP/NAT-PMP routers and a loopback SOAP server), the Linux route
parsers from fixtures (including malformed lines), scheduler
renew times, jitter bounds, backoff cap, lost-mapping and
external-change reports, PCP IPv6 request encoding, IGDv2 action
selection and GetSpecificPortMappingEntry parsing, plus a live
gateway lookup that prints its result without asserting.
Cross-target odin check passes for linux_amd64, windows_amd64
and darwin_arm64.
