package ono

import ono_request "onaz:ono/request"
import "core:mem"
// DEFAULT_PROXY_HEADER is the header that names the client when App_Options.proxy_header is empty.
DEFAULT_PROXY_HEADER :: "X-Forwarded-For"

// Trusted_Range is one trusted proxy address or network. The bytes are in network order; an IPv4
// range uses the first 4 bytes.
Trusted_Range :: ono_request.Trusted_Range

// Request_Env is what a request needs to know about its app that does not depend on the state type.
// app_compile builds it once; a request holds a pointer to it.
Request_Env :: ono_request.Request_Env

// ip_parse reads one IP address and nothing else: a port, brackets or spaces make it fail. An IPv4-mapped
// IPv6 address (::ffff:1.2.3.4) becomes an IPv4 address.
ip_parse :: ono_request.ip_parse

// ip_fold turns an IPv4-mapped IPv6 address into an IPv4 address and leaves every other address as it is.
ip_fold :: ono_request.ip_fold

// ip_bytes writes an address in network order and tells if it is IPv6.
ip_bytes :: ono_request.ip_bytes

// trusted_parse reads one entry of App_Options.trusted_proxies: `unix`, an address or a network.
trusted_parse :: ono_request.trusted_parse

// ip_parse_unfolded parses an IPv6 text without folding, to see how a network was written.
ip_parse_unfolded :: ono_request.ip_parse_unfolded

ip_is_mapped :: ono_request.ip_is_mapped

// range_has tells if the address is inside the network of r. An address of the other family never is.
range_has :: ono_request.range_has

// env_prepare reads trusted_proxies and proxy_header of the options once, into allocator.
// It returns an empty string when all is well, and otherwise the first problem in plain words.
@(private)
env_prepare :: proc(options: App_Options, allocator: mem.Allocator) -> (env: Request_Env, problem: string) {
	env.proxy_header = options.proxy_header if len(options.proxy_header) > 0 else DEFAULT_PROXY_HEADER
	for ch in transmute([]u8)env.proxy_header {
		if !header_token_char(ch) {
			return {}, "the proxy header is not a header name"
		}
	}
	if len(options.trusted_proxies) == 0 {
		return env, ""
	}
	list, err := make([]Trusted_Range, len(options.trusted_proxies), allocator)
	if err != nil {
		return {}, "out of memory"
	}
	count := 0
	for text in options.trusted_proxies {
		r, unix, ok := trusted_parse(text)
		if !ok {
			return {}, "this is not an address, a network or `unix`"
		}
		if unix {
			env.unix_trusted = true
			continue
		}
		list[count] = r
		count += 1
	}
	env.trusted = list[:count]
	return env, ""
}

// header_token_char tells if a byte may be in a header name.
header_token_char :: ono_request.header_token_char

// is_trusted tells if a peer address is a trusted proxy.
is_trusted :: ono_request.is_trusted

// client_address returns the address of the client. It is the address of the peer, unless the peer is a
// trusted proxy: then it is the last address of the proxy header (X-Forwarded-For by default) that is not
// a trusted proxy itself, read from the right. It returns false when the peer address is not known.
// An IPv4-mapped IPv6 address counts as IPv4. A request that never asks for it pays nothing.
client_address :: ono_request.client_address
