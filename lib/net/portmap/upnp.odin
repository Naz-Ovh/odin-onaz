package portmap

// UPnP IGD codecs: SSDP discovery messages, device-description service
// extraction, and SOAP request builders / response-fault parsers, ported
// from crates/fdm-portmap/src/upnp.rs. These procs are pure codecs; live
// HTTP and UDP exchanges live in client.odin. Strings they return are
// allocated with the given allocator unless documented as static.

import "onaz:net/http"
import "core:mem"
import "core:net"
import "core:strings"

// SSDP_MSEARCH is the M-SEARCH request the Rust client sends, verbatim.
SSDP_MSEARCH :: "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"

// Supported WAN connection services, in the Rust client's preference order.
SUPPORTED_SERVICE_TYPES :: [3]string{
	"urn:schemas-upnp-org:service:WANIPConnection:2",
	"urn:schemas-upnp-org:service:WANIPConnection:1",
	"urn:schemas-upnp-org:service:WANPPPConnection:1",
}

ssdp_msearch_request :: proc "contextless" () -> string {
	return SSDP_MSEARCH
}

supported_service_type :: proc "contextless" (service_type: string) -> bool {
	for supported in SUPPORTED_SERVICE_TYPES {
		if service_type == supported {
			return true
		}
	}
	return false
}

write_decimal_to_builder :: proc(b: ^strings.Builder, value: u64) {
	digits: [20]u8
	n := 0
	v := value
	for {
		digits[n] = u8('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, digits[i])
	}
}

// validate_igd_url mirrors Rust validate_url: http/https only, no userinfo
// or fragment, and the host must be the IPv4 gateway that was discovered.
validate_igd_url :: proc(url: string, gateway: net.IP4_Address) -> Portmap_Error {
	if strings.contains(url, "#") {
		return invalid_error("invalid IGD URL")
	}
	parsed, perr := http.parse_url(url)
	if perr != nil {
		return invalid_error("invalid IGD URL")
	}
	if len(parsed.userinfo) > 0 || parsed.has_password || len(parsed.username) > 0 {
		return invalid_error("invalid IGD URL")
	}
	host_ip, ok := net.parse_ip4_address(parsed.host)
	if !ok || host_ip != gateway {
		return invalid_error("IGD URL must point at the discovered gateway")
	}
	return {}
}

// parse_ssdp_location extracts and validates the LOCATION header of one
// SSDP response. The result is allocated with allocator; the caller
// deletes it. Duplicate LOCATION headers and bad status lines are errors.
parse_ssdp_location :: proc(response: string, gateway: net.IP4_Address, allocator := context.allocator) -> (string, Portmap_Error) {
	first_end := strings.index(response, "\r\n")
	first_line := response
	rest := ""
	if first_end >= 0 {
		first_line = response[:first_end]
		rest = response[first_end + 2:]
	}
	if !ssdp_status_ok(first_line) {
		return "", malformed_error("invalid SSDP status")
	}
	location := ""
	found := false
	for len(rest) > 0 {
		line_end := strings.index(rest, "\r\n")
		line := rest
		next := ""
		if line_end >= 0 {
			line = rest[:line_end]
			next = rest[line_end + 2:]
		}
		if len(line) == 0 {
			break
		}
		colon := strings.index_byte(line, ':')
		if colon < 0 {
			return "", malformed_error("invalid SSDP header")
		}
		if eq_ignore_case(line[:colon], "location") {
			if found {
				return "", malformed_error("duplicate SSDP Location")
			}
			value := strings.trim_space(line[colon + 1:])
			if err := validate_igd_url(value, gateway); err.kind != .None {
				return "", err
			}
			location = value
			found = true
		}
		rest = next
		if line_end < 0 {
			break
		}
	}
	if !found {
		return "", malformed_error("missing SSDP Location")
	}
	cloned, cerr := strings.clone(location, allocator)
	if cerr != nil {
		return "", out_of_memory_error()
	}
	return cloned, {}
}

// ssdp_status_ok checks the first two whitespace-separated tokens.
ssdp_status_ok :: proc "contextless" (line: string) -> bool {
	tokens: [2]string
	count := 0
	i := 0
	for i < len(line) && count < 2 {
		for i < len(line) && (line[i] == ' ' || line[i] == '\t') {
			i += 1
		}
		if i >= len(line) {
			break
		}
		start := i
		for i < len(line) && line[i] != ' ' && line[i] != '\t' {
			i += 1
		}
		tokens[count] = line[start:i]
		count += 1
	}
	if count < 2 {
		return false
	}
	return tokens[0] == "HTTP/1.1" && tokens[1] == "200"
}

// Igd_Description is the WAN service extracted from a device description.
// All strings are owned with the parse allocator; free with
// igd_description_destroy.
Igd_Description :: struct {
	service_type: string,
	control_raw:  string,
	url_base:     string,
}

igd_description_destroy :: proc(desc: ^Igd_Description, allocator := context.allocator) {
	if desc == nil {
		return
	}
	if len(desc.service_type) > 0 {
		delete(desc.service_type, allocator)
	}
	if len(desc.control_raw) > 0 {
		delete(desc.control_raw, allocator)
	}
	if len(desc.url_base) > 0 {
		delete(desc.url_base, allocator)
	}
	desc^ = Igd_Description{}
}

// find_wan_service returns the serviceType and controlURL nodes of the
// first supported WAN service, mirroring Rust find_service.
find_wan_service :: proc(node: ^Xml_Node) -> (service_type: ^Xml_Node, control_url: ^Xml_Node, found: bool) {
	if node == nil {
		return nil, nil, false
	}
	if xml_named(node^, "service") {
		if type_node, ok := xml_child(node, "serviceType"); ok {
			if value, verr := xml_value(type_node^, context.temp_allocator); verr.kind == .None {
				supported := supported_service_type(value)
				if len(value) > 0 {
					delete(value, context.temp_allocator)
				}
				if supported {
					if control_node, cok := xml_child(node, "controlURL"); cok {
						return type_node, control_node, true
					}
				}
			}
		}
	}
	for i in 0 ..< len(node.children) {
		if svc, ctrl, ok := find_wan_service(&node.children[i]); ok {
			return svc, ctrl, true
		}
	}
	return nil, nil, false
}

// parse_igd_description parses a device description body and extracts the
// HTTP URLBase (when present), the supported service type and the raw
// controlURL value. The returned strings are owned with allocator.
parse_igd_description :: proc(body: string, allocator := context.allocator) -> (desc: Igd_Description, err: Portmap_Error) {
	root, perr := xml_parse(body, allocator)
	if perr.kind != .None {
		return {}, perr
	}
	defer xml_destroy(root, allocator)
	if base_node, ok := xml_child(&root, "URLBase"); ok {
		value, verr := xml_value(base_node^, allocator)
		if verr.kind != .None {
			return {}, verr
		}
		desc.url_base = value
	}
	type_node, control_node, found := find_wan_service(&root)
	if !found {
		igd_description_destroy(&desc, allocator)
		return {}, invalid_error("IGD has no supported WAN service")
	}
	service_value, serr := xml_value(type_node^, allocator)
	if serr.kind != .None {
		igd_description_destroy(&desc, allocator)
		return {}, serr
	}
	desc.service_type = service_value
	control_value, cerr := xml_value(control_node^, allocator)
	if cerr.kind != .None {
		igd_description_destroy(&desc, allocator)
		return {}, cerr
	}
	desc.control_raw = control_value
	return desc, {}
}

// upnp_mapping_action builds the action name and argument XML for one
// mapping change, mirroring Rust mapping_action element order. A lifetime
// of zero builds a DeletePortMapping. The action is a static string; the
// arguments are allocated with allocator and deleted by the caller. All
// inserted values are constants or validated numeric addresses/ports.
upnp_mapping_arguments :: proc(transport: Transport, internal_client: net.Address, internal_port, external_port: u16, lifetime: u32, allocator := context.allocator) -> (arguments: string, err: Portmap_Error) {
	b := strings.builder_make(allocator)
	defer if err.kind != .None {
		strings.builder_destroy(&b)
	}
	strings.write_string(&b, "<NewRemoteHost></NewRemoteHost><NewExternalPort>")
	write_decimal_to_builder(&b, u64(external_port))
	strings.write_string(&b, "</NewExternalPort><NewProtocol>")
	strings.write_string(&b, transport_name(transport))
	strings.write_string(&b, "</NewProtocol>")
	if lifetime == 0 {
		return strings.to_string(b), {}
	}
	strings.write_string(&b, "<NewInternalPort>")
	write_decimal_to_builder(&b, u64(internal_port))
	strings.write_string(&b, "</NewInternalPort><NewInternalClient>")
	net.address_to_string_builder(internal_client, &b)
	strings.write_string(&b, "</NewInternalClient><NewEnabled>1</NewEnabled><NewPortMappingDescription>FDM BitTorrent</NewPortMappingDescription><NewLeaseDuration>")
	write_decimal_to_builder(&b, u64(lifetime))
	strings.write_string(&b, "</NewLeaseDuration>")
	return strings.to_string(b), {}
}

// upnp_mapping_action builds the action name and argument XML for one
// IPv4 mapping change; see upnp_mapping_arguments for the wire shape.
upnp_mapping_action :: proc(transport: Transport, local_ip: net.IP4_Address, internal_port, external_port: u16, lifetime: u32, allocator := context.allocator) -> (action: string, arguments: string, err: Portmap_Error) {
	args, aerr := upnp_mapping_arguments(transport, net.Address(local_ip), internal_port, external_port, lifetime, allocator)
	if aerr.kind != .None {
		return "", "", aerr
	}
	if lifetime == 0 {
		return "DeletePortMapping", args, {}
	}
	return "AddPortMapping", args, {}
}

// soap_envelope wraps action arguments in a SOAP envelope, mirroring Rust
// envelope. The result is allocated with allocator.
soap_envelope :: proc(service_type, action, arguments: string, allocator := context.allocator) -> (string, Portmap_Error) {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:")
	strings.write_string(&b, action)
	strings.write_string(&b, " xmlns:u=\"")
	strings.write_string(&b, service_type)
	strings.write_string(&b, "\">")
	strings.write_string(&b, arguments)
	strings.write_string(&b, "</u:")
	strings.write_string(&b, action)
	strings.write_string(&b, "></s:Body></s:Envelope>")
	return strings.to_string(b), {}
}

// Soap_Fault is a parsed SOAP fault. description and code are owned with
// the parse allocator when has_fault is set; free with soap_fault_destroy.
Soap_Fault :: struct {
	has_fault:   bool,
	description: string,
	code:        string,
}

soap_fault_destroy :: proc(fault: ^Soap_Fault, allocator := context.allocator) {
	if fault == nil {
		return
	}
	if len(fault.description) > 0 {
		delete(fault.description, allocator)
	}
	if len(fault.code) > 0 {
		delete(fault.code, allocator)
	}
	fault^ = Soap_Fault{}
}

fault_text :: proc(fault_node: ^Xml_Node, name: string, allocator: mem.Allocator) -> (string, bool, Portmap_Error) {
	node_found, ok := xml_find(fault_node, name)
	if !ok {
		return "", false, {}
	}
	value, verr := xml_value(node_found^, allocator)
	if verr.kind != .None {
		return "", false, verr
	}
	return value, true, {}
}

clone_fault_text :: proc(text: string, allocator: mem.Allocator) -> (string, Portmap_Error) {
	cloned, cerr := strings.clone(text, allocator)
	if cerr != nil {
		return "", out_of_memory_error()
	}
	return cloned, {}
}

// check_soap_response parses one SOAP body: it reports any Fault (with the
// UPnP errorDescription/errorCode when present) and whether the expected
// actionResponse element exists. Pass action="" to skip the response check.
// On error the fault is empty and nothing is owned by the caller.
check_soap_response :: proc(body: string, action: string, allocator := context.allocator) -> (fault: Soap_Fault, has_response: bool, err: Portmap_Error) {
	root, perr := xml_parse(body, allocator)
	if perr.kind != .None {
		return {}, false, perr
	}
	defer xml_destroy(root, allocator)
	if len(action) > 0 {
		response_name, cerr := strings.concatenate([]string{action, "Response"}, context.temp_allocator)
		if cerr == nil {
			if _, ok := xml_find(&root, response_name); ok {
				has_response = true
			}
			if len(response_name) > 0 {
				delete(response_name, context.temp_allocator)
			}
		}
	}
	fault_node, is_fault := xml_find(&root, "Fault")
	if !is_fault {
		return {}, has_response, {}
	}
	fault.has_fault = true
	description, has_description, derr := fault_text(fault_node, "errorDescription", allocator)
	if derr.kind != .None {
		return {}, false, derr
	}
	if !has_description {
		fault_string, has_string, serr := fault_text(fault_node, "faultstring", allocator)
		if serr.kind != .None {
			return {}, false, serr
		}
		description = fault_string
		has_description = has_string
	}
	if has_description {
		fault.description = description
	} else {
		default_text, cerr := clone_fault_text("Router rejected request", allocator)
		if cerr.kind != .None {
			return {}, false, cerr
		}
		fault.description = default_text
	}
	code_text, has_code, code_err := fault_text(fault_node, "errorCode", allocator)
	if code_err.kind != .None {
		soap_fault_destroy(&fault, allocator)
		return {}, false, code_err
	}
	if has_code {
		fault.code = code_text
	} else {
		default_code, cerr := clone_fault_text("unknown", allocator)
		if cerr.kind != .None {
			soap_fault_destroy(&fault, allocator)
			return {}, false, cerr
		}
		fault.code = default_code
	}
	return fault, has_response, {}
}

// parse_soap_fault is check_soap_response without the response-name check.
parse_soap_fault :: proc(body: string, allocator := context.allocator) -> (Soap_Fault, Portmap_Error) {
	fault, _, err := check_soap_response(body, "", allocator)
	return fault, err
}
// ---- IGDv2: AddAnyPortMapping and GetSpecificPortMappingEntry ----

// upnp_service_supports_any reports whether a WAN service type is a
// version-2 service (WANIPConnection:2 / WANPPPConnection:2), which
// offers AddAnyPortMapping. Version-1 services only ever see
// AddPortMapping from this package.
upnp_service_supports_any :: proc(service_type: string) -> bool {
	return strings.has_suffix(service_type, ":2")
}

// upnp_mapping_action_for picks the mapping action for service_type:
// DeletePortMapping for a zero lifetime, AddAnyPortMapping for a
// creation on a version-2 service (the router assigns the external
// port, so external_port may be zero), and AddPortMapping otherwise.
// The internal client may be IPv4 or IPv6. Arguments are allocated
// with allocator; the action is a static string.
upnp_mapping_action_for :: proc(service_type: string, transport: Transport, internal_client: net.Address, internal_port, external_port: u16, lifetime: u32, allocator := context.allocator) -> (action: string, arguments: string, err: Portmap_Error) {
	args, aerr := upnp_mapping_arguments(transport, internal_client, internal_port, external_port, lifetime, allocator)
	if aerr.kind != .None {
		return "", "", aerr
	}
	if lifetime == 0 {
		return "DeletePortMapping", args, {}
	}
	if upnp_service_supports_any(service_type) {
		return "AddAnyPortMapping", args, {}
	}
	return "AddPortMapping", args, {}
}

// upnp_specific_mapping_action builds the GetSpecificPortMappingEntry
// request arguments for one external port and protocol.
upnp_specific_mapping_action :: proc(transport: Transport, external_port: u16, allocator := context.allocator) -> (action: string, arguments: string, err: Portmap_Error) {
	b := strings.builder_make(allocator)
	defer if err.kind != .None {
		strings.builder_destroy(&b)
	}
	strings.write_string(&b, "<NewRemoteHost></NewRemoteHost><NewExternalPort>")
	write_decimal_to_builder(&b, u64(external_port))
	strings.write_string(&b, "</NewExternalPort><NewProtocol>")
	strings.write_string(&b, transport_name(transport))
	strings.write_string(&b, "</NewProtocol>")
	return "GetSpecificPortMappingEntry", strings.to_string(b), {}
}

// Upnp_Specific_Mapping is the entry the router reports for one
// external port. description is owned with the parse allocator;
// release with upnp_specific_mapping_destroy.
Upnp_Specific_Mapping :: struct {
	internal_client: net.Address,
	internal_port:   u16,
	enabled:         bool,
	description:     string,
	lease_duration:  u32,
}

upnp_specific_mapping_destroy :: proc(mapping: ^Upnp_Specific_Mapping, allocator := context.allocator) {
	if mapping == nil {
		return
	}
	if len(mapping.description) > 0 {
		delete(mapping.description, allocator)
	}
	mapping^ = Upnp_Specific_Mapping{}
}

upnp_specific_mapping_matches :: proc "contextless" (mapping: Upnp_Specific_Mapping, expected_client: net.Address, expected_port: u16) -> bool {
	return mapping.internal_client == expected_client && mapping.internal_port == expected_port
}

specific_text :: proc(root: ^Xml_Node, name: string, allocator: mem.Allocator) -> (text: string, present: bool, err: Portmap_Error) {
	node_found, ok := xml_find(root, name)
	if !ok {
		return "", false, {}
	}
	value, verr := xml_value(node_found^, allocator)
	if verr.kind != .None {
		return "", false, verr
	}
	return value, true, {}
}

// parse_upnp_specific_mapping_response parses a
// GetSpecificPortMappingEntryResponse body. NewInternalPort and
// NewInternalClient are required; the remaining fields default when
// absent. On error nothing is retained by the result.
parse_upnp_specific_mapping_response :: proc(body: string, allocator := context.allocator) -> (mapping: Upnp_Specific_Mapping, err: Portmap_Error) {
	root, perr := xml_parse(body, allocator)
	if perr.kind != .None {
		return {}, perr
	}
	defer xml_destroy(root, allocator)
	defer if err.kind != .None {
		upnp_specific_mapping_destroy(&mapping, allocator)
	}
	port_text, has_port, port_err := specific_text(&root, "NewInternalPort", allocator)
	if port_err.kind != .None {
		return {}, port_err
	}
	defer if len(port_text) > 0 {
		delete(port_text, allocator)
	}
	if !has_port {
		return {}, malformed_error("missing UPnP internal port")
	}
	port_num, port_ok := parse_u32_decimal(port_text)
	if !port_ok || port_num == 0 || port_num > u32(max(u16)) {
		return {}, malformed_error("invalid UPnP internal port")
	}
	mapping.internal_port = u16(port_num)
	client_text, has_client, client_err := specific_text(&root, "NewInternalClient", allocator)
	if client_err.kind != .None {
		return {}, client_err
	}
	defer if len(client_text) > 0 {
		delete(client_text, allocator)
	}
	if !has_client {
		return {}, malformed_error("missing UPnP internal client")
	}
	client_addr: net.Address
	if ip4, ok4 := net.parse_ip4_address(client_text); ok4 {
		client_addr = ip4
	} else if ip6, ok6 := net.parse_ip6_address(client_text); ok6 {
		client_addr = ip6
	} else {
		return {}, malformed_error("invalid UPnP internal client")
	}
	mapping.internal_client = client_addr
	enabled_text, has_enabled, enabled_err := specific_text(&root, "NewEnabled", allocator)
	if enabled_err.kind != .None {
		return {}, enabled_err
	}
	defer if len(enabled_text) > 0 {
		delete(enabled_text, allocator)
	}
	if has_enabled {
		mapping.enabled = enabled_text == "1" || eq_ignore_case(enabled_text, "true")
	}
	desc_text, has_desc, desc_err := specific_text(&root, "NewPortMappingDescription", allocator)
	if desc_err.kind != .None {
		return {}, desc_err
	}
	if has_desc {
		mapping.description = desc_text
	}
	lease_text, has_lease, lease_err := specific_text(&root, "NewLeaseDuration", allocator)
	if lease_err.kind != .None {
		return {}, lease_err
	}
	defer if len(lease_text) > 0 {
		delete(lease_text, allocator)
	}
	if has_lease {
		lease_num, lease_ok := parse_u32_decimal(lease_text)
		if !lease_ok {
			return {}, malformed_error("invalid UPnP lease duration")
		}
		mapping.lease_duration = lease_num
	}
	return mapping, {}
}

// parse_upnp_external_port extracts NewExternalPort (the port an
// AddAnyPortMapping response assigned) from a SOAP body.
parse_upnp_external_port :: proc(body: string, allocator := context.allocator) -> (u16, bool) {
	root, perr := xml_parse(body, allocator)
	if perr.kind != .None {
		return 0, false
	}
	defer xml_destroy(root, allocator)
	text, present, terr := specific_text(&root, "NewExternalPort", allocator)
	if terr.kind != .None || !present {
		return 0, false
	}
	defer delete(text, allocator)
	num, ok := parse_u32_decimal(text)
	if !ok || num == 0 || num > u32(max(u16)) {
		return 0, false
	}
	return u16(num), true
}
