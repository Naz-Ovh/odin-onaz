package portmap

// Blocking mapper clients over core:net UDP (PCP / NAT-PMP) and onaz:net/http
// (UPnP IGD SOAP), ported from the Rust crate's udp.rs and upnp.rs client
// behavior: three attempts with doubling waits (PCP starts at 3s with
// +-10% jitter, NAT-PMP at 250ms), unrelated replies ignored until the
// attempt deadline, duplicate create/delete acknowledgements filtered, and
// granted leases validated before they reach the caller. Callers pass
// the router endpoint in; discover_gateways (gateway.odin) reads it
// from the OS routing table per family, and PCP also speaks to IPv6
// gateways (udp_client_open_ipv6).

import "onaz:net/http"
import "core:crypto"
import "core:mem"
import "core:net"
import "core:strings"
import "core:time"

HTTP_TIMEOUT :: 5 * time.Second
SSDP_DISCOVERY_WINDOW :: 3 * time.Second
UDP_RECV_BUFFER :: 1101
SSDP_RECV_BUFFER :: 8193
UDP_ATTEMPTS :: 3

// ---- shared HTTP exchange (UPnP description fetch and SOAP) ----

// http_exchange performs one request through onaz:net/http and reads the whole
// body (at most MAX_BODY_BYTES). The body is allocated with allocator; the
// caller deletes it. Redirects are not followed, matching the Rust client.
http_exchange :: proc(method: http.Method, url: string, headers: []http.Header, body: []u8, allocator := context.allocator) -> (status: u16, resp_body: []u8, err: Portmap_Error) {
	conn, merr := new(http.Conn, allocator)
	if merr != nil {
		return 0, nil, out_of_memory_error()
	}
	defer {
		http.close(conn)
		free(conn, allocator)
	}
	if derr := http.dial(conn, url, allocator); derr != nil {
		return 0, nil, http_error_wrap(derr)
	}
	if serr := http.set_read_timeout(conn, HTTP_TIMEOUT); serr != nil {
		return 0, nil, http_error_wrap(serr)
	}
	if serr := http.send(conn, http.Request{method = method, url = url, headers = headers, body = body}); serr != nil {
		return 0, nil, http_error_wrap(serr)
	}
	resp, rerr := http.read_head(conn, allocator)
	if rerr != nil {
		return 0, nil, http_error_wrap(rerr)
	}
	defer http.free_response(resp, allocator)
	if content_length, has_length := resp.content_length.(u64); has_length && content_length > u64(MAX_BODY_BYTES) {
		return 0, nil, malformed_error("IGD body exceeds 1 MiB")
	}
	dyn_body := make([dynamic]u8, 0, 8192, allocator)
	buf := make([]u8, 8192, allocator)
	defer delete(buf, allocator)
	for {
		count, done, berr := http.read_body(conn, buf)
		if berr != nil {
			delete(dyn_body)
			return 0, nil, http_error_wrap(berr)
		}
		if count > 0 {
			if count > MAX_BODY_BYTES - len(dyn_body) {
				delete(dyn_body)
				return 0, nil, malformed_error("IGD body exceeds 1 MiB")
			}
			for i in 0 ..< count {
				if _, aerr := append(&dyn_body, buf[i]); aerr != nil {
					delete(dyn_body)
					return 0, nil, out_of_memory_error()
				}
			}
		}
		if done {
			break
		}
		if count == 0 {
			break
		}
	}
	exact := make([]u8, len(dyn_body), allocator)
	copy(exact, dyn_body[:])
	delete(dyn_body)
	return resp.status, exact, {}
}

// resolve_route_ipv4 reports the IPv4 interface address a UDP socket would
// use toward peer, by sending one empty datagram (routers drop it) and
// reading back the bound endpoint. core:net has no UDP connect, so this is
// the route lookup the Rust client gets from a connected socket.
resolve_route_ipv4 :: proc(socket: net.UDP_Socket, peer: net.Endpoint) -> (net.IP4_Address, bool) {
	if _, serr := net.send_udp(socket, {}, peer); serr != nil {
		return {}, false
	}
	ep, eperr := net.bound_endpoint(socket)
	if eperr != nil {
		return {}, false
	}
	ip4, ok := ep.address.(net.IP4_Address)
	return ip4, ok
}

// resolve_route_ipv6 is resolve_route_ipv4 for an IPv6 peer.
resolve_route_ipv6 :: proc(socket: net.UDP_Socket, peer: net.Endpoint) -> (net.IP6_Address, bool) {
	if _, serr := net.send_udp(socket, {}, peer); serr != nil {
		return {}, false
	}
	ep, eperr := net.bound_endpoint(socket)
	if eperr != nil {
		return {}, false
	}
	ip6, ok := ep.address.(net.IP6_Address)
	return ip6, ok
}

// ---- UDP client (PCP and NAT-PMP) ----

// Udp_Client is one bound UDP socket talking to a router at endpoint.
// The zero value is closed; open with udp_client_open and release with
// udp_client_destroy.
Udp_Client :: struct {
	socket:       net.UDP_Socket,
	router:       net.Endpoint,
	method:       Method,
	local_ip:     net.IP4_Address,
	local_ip6:    net.IP6_Address,
	is_ipv6:      bool,
	public_ip:    net.IP4_Address,
	nonce:        [12]u8,
	open:         bool,
	initial_wait: time.Duration,
	attempts:     int,
	buffer:       []u8,
	allocator:    mem.Allocator,
}

udp_client_destroy :: proc(client: ^Udp_Client, allocator := context.allocator) {
	if client == nil {
		return
	}
	if client.open {
		net.close(client.socket)
	}
	if len(client.buffer) > 0 {
		delete(client.buffer, allocator)
	}
	client^ = Udp_Client{}
}

// udp_client_open binds a UDP socket for router (an IPv4 endpoint, usually
// gateway:5351). When local_ip is the zero address it is resolved from the
// route toward the router; pass it explicitly to skip the probe datagram.
// For NAT_Pmp callers then call udp_client_address before mapping.
udp_client_open :: proc(router: net.Endpoint, method: Method, local_ip: net.IP4_Address = {}, allocator := context.allocator) -> (Udp_Client, Portmap_Error) {
	if method == .Upnp {
		return {}, invalid_error("UPnP is not a UDP mapping protocol")
	}
	if method != .Pcp && method != .Nat_Pmp {
		return {}, invalid_error("unknown UDP mapping method")
	}
	router_ip, is_v4 := router.address.(net.IP4_Address)
	if !is_v4 || !ipv4_is_usable(router_ip) || endpoint_port_u16(router) == 0 {
		return {}, invalid_error("IPv4 gateway required")
	}
	socket, serr := net.make_bound_udp_socket(net.IP4_Any, 0)
	if serr != nil {
		return {}, net_error_wrap(net.Network_Error(serr))
	}
	local := local_ip
	if ipv4_is_unspecified(local) {
		resolved, ok := resolve_route_ipv4(socket, router)
		if !ok || ipv4_is_unspecified(resolved) {
			net.close(socket)
			return {}, invalid_error("IPv4 gateway required")
		}
		local = resolved
	}
	buffer := make([]u8, UDP_RECV_BUFFER, allocator)
	client := Udp_Client{
		socket = socket,
		router = router,
		method = method,
		local_ip = local,
		open = true,
		attempts = UDP_ATTEMPTS,
		buffer = buffer,
		allocator = allocator,
	}
	if method == .Pcp {
		client.initial_wait = 3 * time.Second
		crypto.rand_bytes(client.nonce[:])
	} else {
		client.initial_wait = 250 * time.Millisecond
	}
	return client, {}
}

// udp_client_open_ipv6 binds a UDP IPv6 socket for PCP against an
// IPv6 router (usually gateway:5351). NAT-PMP has no IPv6 form, so
// the method is always PCP. When local_ip is the zero address it is
// resolved from the route toward the router, like udp_client_open.
@(require_results)
udp_client_open_ipv6 :: proc(router: net.Endpoint, local_ip: net.IP6_Address = {}, allocator := context.allocator) -> (Udp_Client, Portmap_Error) {
	router_ip6, is_v6 := router.address.(net.IP6_Address)
	if !is_v6 || !ipv6_is_usable(router_ip6) || endpoint_port_u16(router) == 0 {
		return {}, invalid_error("IPv6 gateway required")
	}
	socket, serr := net.make_bound_udp_socket(net.IP6_Any, 0)
	if serr != nil {
		return {}, net_error_wrap(net.Network_Error(serr))
	}
	local := local_ip
	if local == net.IP6_Any {
		resolved, ok := resolve_route_ipv6(socket, router)
		if !ok || resolved == net.IP6_Any {
			net.close(socket)
			return {}, invalid_error("IPv6 gateway required")
		}
		local = resolved
	}
	buffer := make([]u8, UDP_RECV_BUFFER, allocator)
	client := Udp_Client{
		socket = socket,
		router = router,
		method = .Pcp,
		local_ip6 = local,
		is_ipv6 = true,
		open = true,
		attempts = UDP_ATTEMPTS,
		buffer = buffer,
		allocator = allocator,
	}
	client.initial_wait = 3 * time.Second
	crypto.rand_bytes(client.nonce[:])
	return client, {}
}

// udp_client_address fetches and validates the NAT-PMP external address.
// For PCP it is a no-op, matching the Rust client.
udp_client_address :: proc(client: ^Udp_Client) -> Portmap_Error {
	if client == nil || !client.open {
		return invalid_error("UDP client is not open")
	}
	if client.method != .Nat_Pmp {
		return {}
	}
	request := natpmp_address_request()
	result := udp_exchange(client, request[:], .Address, .Udp, 0, false)
	if result.err.kind != .None {
		return result.err
	}
	if !ipv4_is_usable(result.address) {
		return invalid_error("invalid NAT-PMP external address")
	}
	client.public_ip = result.address
	return {}
}

// udp_client_map creates (lifetime > 0) or deletes (lifetime == 0) one
// transport mapping and validates the granted lease like the Rust client.
udp_client_map :: proc(client: ^Udp_Client, transport: Transport, internal_port: u16, suggested: net.Endpoint, lifetime: u32) -> (Lease, Portmap_Error) {
	if client == nil || !client.open {
		return {}, invalid_error("UDP client is not open")
	}
	if internal_port == 0 {
		return {}, invalid_error("listen port must be between 1 and 65535")
	}
	if !request_lifetime_valid(lifetime) {
		return {}, invalid_error("lease must be 60-86400 seconds")
	}
	deleting := lifetime == 0
	result: Decode_Result
	switch client.method {
	case .Pcp:
		request: [60]u8
		if client.is_ipv6 {
			request = pcp_request_ipv6(client.local_ip6, client.nonce, transport, internal_port, suggested, lifetime)
		} else {
			request = pcp_request(client.local_ip, client.nonce, transport, internal_port, suggested, lifetime)
		}
		result = udp_exchange(client, request[:], .Pcp_Map, transport, internal_port, deleting)
	case .Nat_Pmp:
		external_port: u16 = 0
		if !deleting {
			external_port = endpoint_port_u16(suggested)
		}
		request := natpmp_request(transport, internal_port, external_port, lifetime)
		result = udp_exchange(client, request[:], .Nat_Pmp_Map, transport, internal_port, deleting)
	case .Upnp:
		return {}, invalid_error("UPnP is not a UDP mapping protocol")
	}
	if result.err.kind != .None {
		return {}, result.err
	}
	if lerr := validate_router_lease(result.lease, deleting); lerr.kind != .None {
		return {}, lerr
	}
	return result.lease, {}
}

Udp_Job :: enum {
	Address,
	Pcp_Map,
	Nat_Pmp_Map,
}

udp_decode_job :: proc(client: ^Udp_Client, job: Udp_Job, data: []u8, transport: Transport, internal_port: u16) -> Decode_Result {
	switch job {
	case .Address:
		return natpmp_address_decode(data)
	case .Pcp_Map:
		return pcp_reply_decode(data, client.nonce, transport, internal_port)
	case .Nat_Pmp_Map:
		return natpmp_reply_decode(data, transport, internal_port, client.public_ip)
	}
	return {}
}

// pcp_jitter applies the RFC 6887 +-10% retry jitter the Rust client uses.
pcp_jitter :: proc(wait: time.Duration) -> time.Duration {
	bytes: [2]u8
	crypto.rand_bytes(bytes[:])
	factor := 0.9 + 0.2 * f64(u16(bytes[0]) << 8 | u16(bytes[1])) / f64(max(u16))
	return time.Duration(f64(wait) * factor)
}

// udp_exchange sends request up to client.attempts times with doubling
// waits, ignoring unrelated packets (and, for mappings, acknowledgements
// whose zero lifetime does not match this exchange) until each deadline.
udp_exchange :: proc(client: ^Udp_Client, request: []u8, job: Udp_Job, transport: Transport, internal_port: u16, deleting: bool) -> Decode_Result {
	delay := client.initial_wait
	attempts := client.attempts
	if attempts <= 0 {
		attempts = UDP_ATTEMPTS
	}
	for attempt in 0 ..< attempts {
		_ = attempt
		if sent, serr := net.send_udp(client.socket, request, client.router); serr != nil || sent != len(request) {
			err_value: net.Network_Error = nil
			if serr != nil {
				err_value = net.Network_Error(serr)
			}
			return Decode_Result{matched = true, err = net_error_wrap(err_value)}
		}
		wait := delay
		if client.method == .Pcp {
			wait = pcp_jitter(delay)
		}
		deadline := time.time_add(time.now(), wait)
		for {
			remaining := time.diff(time.now(), deadline)
			if remaining <= 0 {
				break
			}
			if serr := net.set_option(client.socket, net.Socket_Option.Receive_Timeout, remaining); serr != nil {
				return Decode_Result{matched = true, err = net_error_wrap(net.Network_Error(serr))}
			}
			count, source, rerr := net.recv_udp(client.socket, client.buffer)
			if rerr != nil {
				break
			}
			if count > PCP_MAX_REPLY_BYTES || source != client.router {
				continue
			}
			decoded := udp_decode_job(client, job, client.buffer[:count], transport, internal_port)
			if !decoded.matched {
				continue
			}
			if job != .Address && decoded.err.kind == .None && ((decoded.lease.lifetime == 0) != deleting) {
				continue
			}
			return decoded
		}
		delay *= 2
	}
	return Decode_Result{matched = true, err = timeout_error()}
}

// ---- UPnP IGD client ----

// Upnp_Client is one discovered IGD service. Strings are owned with the
// allocator given at discovery (or by the caller for a hand-built client);
// release with upnp_client_destroy using the same allocator.
Upnp_Client :: struct {
	control_url: string,
	service_type: string,
	local_ip:        net.IP4_Address,
	local_ip6:       net.IP6_Address,
	has_local_ipv6:  bool,
	external_ip:    net.IP4_Address,
	external_ip6:   net.IP6_Address,
	has_external_ipv6: bool,
	open:              bool,
	allocator:         mem.Allocator,
}

upnp_client_destroy :: proc(client: ^Upnp_Client, allocator := context.allocator) {
	if client == nil {
		return
	}
	if len(client.control_url) > 0 {
		delete(client.control_url, allocator)
	}
	if len(client.service_type) > 0 {
		delete(client.service_type, allocator)
	}
	client^ = Upnp_Client{}
}

http_status_error :: proc(prefix: string, status: u16, allocator := context.allocator) -> Portmap_Error {
	b := strings.builder_make(allocator)
	strings.write_string(&b, prefix)
	write_decimal_to_builder(&b, u64(status))
	return Portmap_Error{kind = .Http, message = strings.to_string(b), message_owned = true}
}

// upnp_client_from_description fetches one device description, resolves and
// validates its control URL against gateway, then reads the external IP.
upnp_client_from_description :: proc(location_url: string, gateway, local_ip: net.IP4_Address, allocator := context.allocator) -> (Upnp_Client, Portmap_Error) {
	status, body, herr := http_exchange(.GET, location_url, nil, nil, allocator)
	if herr.kind != .None {
		return {}, herr
	}
	if status < 200 || status >= 300 {
		delete(body, allocator)
		return {}, http_status_error("IGD description: HTTP ", status, allocator)
	}
	desc, derr := parse_igd_description(transmute(string)body, allocator)
	delete(body, allocator)
	if derr.kind != .None {
		return {}, derr
	}
	defer igd_description_destroy(&desc, allocator)
	base_url := location_url
	if len(desc.url_base) > 0 {
		if verr := validate_igd_url(desc.url_base, gateway); verr.kind != .None {
			return {}, verr
		}
		base_url = desc.url_base
	}
	control_url, rerr := http.resolve_location(base_url, desc.control_raw, allocator)
	if rerr != nil {
		return {}, http_error_wrap(rerr)
	}
	if verr := validate_igd_url(control_url, gateway); verr.kind != .None {
		delete(control_url, allocator)
		return {}, verr
	}
	client := Upnp_Client{
		control_url = control_url,
		service_type = desc.service_type,
		local_ip = local_ip,
		open = true,
		allocator = allocator,
	}
	desc.service_type = ""
	if rerr2 := upnp_client_refresh_address(&client, allocator); rerr2.kind != .None {
		upnp_client_destroy(&client, allocator)
		return {}, rerr2
	}
	return client, {}
}

// upnp_discover sends one SSDP M-SEARCH toward gateway and returns the
// first usable IGD, mirroring Rust Client::discover (3s window, at most 8
// distinct locations). core:net cannot set the IP multicast TTL, so the
// SSDP request goes out with the socket default TTL (Rust sets 2).
upnp_discover :: proc(gateway: net.IP4_Address, allocator := context.allocator) -> (Upnp_Client, Portmap_Error) {
	if !ipv4_is_usable(gateway) {
		return {}, invalid_error("IPv4 gateway required")
	}
	gateway_ep := net.Endpoint{address = gateway, port = SSDP_MULTICAST_PORT}
	socket, serr := net.make_bound_udp_socket(net.IP4_Any, 0)
	if serr != nil {
		return {}, net_error_wrap(net.Network_Error(serr))
	}
	local_ip, ok := resolve_route_ipv4(socket, gateway_ep)
	if !ok || ipv4_is_unspecified(local_ip) {
		net.close(socket)
		return {}, invalid_error("IPv4 gateway required")
	}
	locations := make([dynamic]string, 0, 8, allocator)
	defer {
		for location in locations {
			delete(location, allocator)
		}
		delete(locations)
	}
	msearch := SSDP_MSEARCH
	if _, werr := net.send_udp(socket, transmute([]byte)msearch, net.Endpoint{address = net.IP4_Address{239, 255, 255, 250}, port = SSDP_MULTICAST_PORT}); werr != nil {
		net.close(socket)
		return {}, net_error_wrap(net.Network_Error(werr))
	}
	buffer: [SSDP_RECV_BUFFER]u8
	deadline := time.time_add(time.now(), SSDP_DISCOVERY_WINDOW)
	for recv_count in 0 ..< 64 {
		_ = recv_count
		remaining := time.diff(time.now(), deadline)
		if remaining <= 0 {
			break
		}
		if oerr := net.set_option(socket, net.Socket_Option.Receive_Timeout, remaining); oerr != nil {
			break
		}
		count, source, rerr := net.recv_udp(socket, buffer[:])
		if rerr != nil {
			break
		}
		if count > 8192 {
			continue
		}
		source_ip, is_v4 := source.address.(net.IP4_Address)
		if !is_v4 || source_ip != gateway {
			continue
		}
		location, lerr := parse_ssdp_location(transmute(string)buffer[:count], gateway, allocator)
		if lerr.kind != .None {
			continue
		}
		duplicate := false
		for existing in locations {
			if existing == location {
				duplicate = true
			}
		}
		if duplicate {
			delete(location, allocator)
			continue
		}
		if _, aerr := append(&locations, location); aerr != nil {
			delete(location, allocator)
			net.close(socket)
			return {}, out_of_memory_error()
		}
		if len(locations) >= 8 {
			break
		}
	}
	net.close(socket)
	first_err: Portmap_Error
	have_err := false
	for location in locations {
		client, derr := upnp_client_from_description(location, gateway, local_ip, allocator)
		if derr.kind == .None {
			if have_err {
				portmap_error_destroy(&first_err, allocator)
			}
			return client, {}
		}
		if !have_err {
			first_err = derr
			have_err = true
		} else {
			portmap_error_destroy(&derr, allocator)
		}
	}
	if have_err {
		return {}, first_err
	}
	return {}, invalid_error("no SSDP responses from gateway")
}

// upnp_client_refresh_address re-reads the external IPv4 address.
upnp_client_refresh_address :: proc(client: ^Upnp_Client, allocator := context.allocator) -> Portmap_Error {
	if client == nil || !client.open {
		return invalid_error("UPnP client is not open")
	}
	body, serr := upnp_soap_call(client, "GetExternalIPAddress", "", allocator)
	if serr.kind != .None {
		return serr
	}
	defer delete(body, allocator)
	root, perr := xml_parse(transmute(string)body, allocator)
	if perr.kind != .None {
		return perr
	}
	defer xml_destroy(root, allocator)
	node_found, ok := xml_find(&root, "NewExternalIPAddress")
	if !ok {
		return malformed_error("missing UPnP external IP")
	}
	text, verr := xml_value(node_found^, allocator)
	if verr.kind != .None {
		return verr
	}
	defer delete(text, allocator)
	ip4, pok := net.parse_ip4_address(text)
	if !pok {
		return malformed_error("invalid UPnP external IP")
	}
	if !ipv4_is_usable(ip4) {
		return invalid_error("invalid UPnP external IP")
	}
	client.external_ip = ip4
	return {}
}

// upnp_client_map creates (lifetime > 0) or deletes (lifetime == 0) one
// mapping through SOAP and reports the requested external endpoint.
upnp_client_map :: proc(client: ^Upnp_Client, transport: Transport, internal_port, external_port: u16, lifetime: u32, allocator := context.allocator) -> (Lease, Portmap_Error) {
	if client == nil || !client.open {
		return {}, invalid_error("UPnP client is not open")
	}
	if internal_port == 0 {
		return {}, invalid_error("listen port must be between 1 and 65535")
	}
	if !request_lifetime_valid(lifetime) {
		return {}, invalid_error("lease must be 60-86400 seconds")
	}
	local_addr: net.Address = net.Address(client.local_ip)
	if client.has_local_ipv6 {
		local_addr = client.local_ip6
	}
	action, arguments, aerr := upnp_mapping_action_for(client.service_type, transport, local_addr, internal_port, external_port, lifetime, allocator)
	if aerr.kind != .None {
		return {}, aerr
	}
	defer delete(arguments, allocator)
	body, serr := upnp_soap_call(client, action, arguments, allocator)
	if serr.kind != .None {
		return {}, serr
	}
	assigned_port := external_port
	if action == "AddAnyPortMapping" {
		if any_port, port_ok := parse_upnp_external_port(transmute(string)body, allocator); port_ok {
			assigned_port = any_port
		} else if external_port == 0 {
			delete(body, allocator)
			return {}, malformed_error("missing UPnP external port")
		}
	}
	delete(body, allocator)
	external_addr: net.Address = net.Address(client.external_ip)
	if client.has_external_ipv6 {
		external_addr = client.external_ip6
	}
	return Lease{
		external = net.Endpoint{address = external_addr, port = int(assigned_port)},
		lifetime = lifetime,
	}, {}
}

// upnp_client_get_specific_mapping reads back the entry the router
// holds for external_port and transport (IGD GetSpecificPortMappingEntry),
// so callers can verify a mapping is really present. The returned
// description is owned with allocator; release it with
// upnp_specific_mapping_destroy.
@(require_results)
upnp_client_get_specific_mapping :: proc(client: ^Upnp_Client, transport: Transport, external_port: u16, allocator := context.allocator) -> (Upnp_Specific_Mapping, Portmap_Error) {
	if client == nil || !client.open {
		return {}, invalid_error("UPnP client is not open")
	}
	if external_port == 0 {
		return {}, invalid_error("external port must be between 1 and 65535")
	}
	_, arguments, aerr := upnp_specific_mapping_action(transport, external_port, allocator)
	if aerr.kind != .None {
		return {}, aerr
	}
	defer delete(arguments, allocator)
	body, serr := upnp_soap_call(client, "GetSpecificPortMappingEntry", arguments, allocator)
	if serr.kind != .None {
		return {}, serr
	}
	defer delete(body, allocator)
	return parse_upnp_specific_mapping_response(transmute(string)body, allocator)
}

// upnp_soap_call performs one SOAP action, mirroring Rust soap: a Fault in
// any status is a Router error quoting the router text, a non-2xx status
// without a fault is an HTTP error, and success needs the response node.
// The returned body is allocated with allocator; the caller deletes it.
upnp_soap_call :: proc(client: ^Upnp_Client, action, arguments: string, allocator := context.allocator) -> ([]u8, Portmap_Error) {
	envelope, eerr := soap_envelope(client.service_type, action, arguments, allocator)
	if eerr.kind != .None {
		return nil, eerr
	}
	defer delete(envelope, allocator)
	soap_action, cerr := strings.concatenate([]string{"\"", client.service_type, "#", action, "\""}, context.temp_allocator)
	if cerr != nil {
		return nil, out_of_memory_error()
	}
	defer delete(soap_action, context.temp_allocator)
	headers: [2]http.Header = {
		{name = "Content-Type", value = "text/xml; charset=\"utf-8\""},
		{name = "SOAPAction", value = soap_action},
	}
	status, body, herr := http_exchange(.POST, client.control_url, headers[:], transmute([]byte)envelope, allocator)
	if herr.kind != .None {
		return nil, herr
	}
	fault, has_response, ferr := check_soap_response(transmute(string)body, action, allocator)
	if ferr.kind != .None {
		delete(body, allocator)
		return nil, ferr
	}
	if fault.has_fault {
		code_num, code_ok := parse_u32_decimal(fault.code)
		delete(body, allocator)
		router_err := owned_router_error(code_num, code_ok, fault.description)
		fault.description = ""
		soap_fault_destroy(&fault, allocator)
		return nil, router_err
	}
	if status < 200 || status >= 300 {
		delete(body, allocator)
		prefix, _ := strings.concatenate([]string{"UPnP ", action, ": HTTP "}, context.temp_allocator)
		status_err := http_status_error(prefix, status, allocator)
		delete(prefix, context.temp_allocator)
		return nil, status_err
	}
	if !has_response {
		delete(body, allocator)
		return nil, malformed_error("missing UPnP response")
	}
	return body, {}
}

// ---- mapper dispatch over either client ----

Mapper :: union {
	^Udp_Client,
	^Upnp_Client,
}

mapper_method :: proc(mapper: Mapper) -> Method {
	switch client in mapper {
	case ^Udp_Client:
		return client.method
	case ^Upnp_Client:
		return .Upnp
	case:
		return .Pcp
	}
}

// mapper_map creates or deletes one mapping through either client.
mapper_map :: proc(mapper: Mapper, transport: Transport, internal_port: u16, suggested: net.Endpoint, lifetime: u32) -> (Lease, Portmap_Error) {
	switch client in mapper {
	case ^Udp_Client:
		return udp_client_map(client, transport, internal_port, suggested, lifetime)
	case ^Upnp_Client:
		return upnp_client_map(client, transport, internal_port, endpoint_port_u16(suggested), lifetime, client.allocator)
	case:
		return {}, invalid_error("no mapper client")
	}
}

// map_both creates the TCP and UDP leases for config through mapper. When
// the UDP mapping fails the TCP lease is rolled back (deleted); a failed
// rollback reports that instead of the original error, as the Rust
// session does. The suggested external endpoint is 0.0.0.0:port.
map_both :: proc(mapper: Mapper, config: Config) -> (Mapping, Portmap_Error) {
	if verr := validate_config(config); verr.kind != .None {
		return {}, verr
	}
	suggested := net.Endpoint{address = net.IP4_Any, port = int(config.port)}
	tcp_lease, terr := mapper_map(mapper, .Tcp, config.port, suggested, config.lifetime)
	if terr.kind != .None {
		return {}, terr
	}
	udp_lease, uerr := mapper_map(mapper, .Udp, config.port, suggested, config.lifetime)
	if uerr.kind != .None {
		_, rerr := mapper_map(mapper, .Tcp, config.port, tcp_lease.external, 0)
		if rerr.kind == .None {
			return {}, uerr
		}
		portmap_error_destroy(&uerr)
		portmap_error_destroy(&rerr)
		return {}, invalid_error("UDP mapping and TCP rollback failed")
	}
	return Mapping{
		method = mapper_method(mapper),
		tcp = tcp_lease.external,
		udp = udp_lease.external,
		tcp_lifetime = tcp_lease.lifetime,
		udp_lifetime = udp_lease.lifetime,
	}, {}
}

// close_mapping deletes both leases of mapping, attempting UDP even when
// TCP deletion fails, and reports the TCP failure first when both fail.
close_mapping :: proc(mapper: Mapper, mapping: Mapping, internal_port: u16) -> Portmap_Error {
	_, tcp_err := mapper_map(mapper, .Tcp, internal_port, mapping.tcp, 0)
	_, udp_err := mapper_map(mapper, .Udp, internal_port, mapping.udp, 0)
	if tcp_err.kind != .None {
		portmap_error_destroy(&udp_err)
		return tcp_err
	}
	return udp_err
}
