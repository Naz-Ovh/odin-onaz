package ono

import "core:strings"

// A method is a bit number below 32. Bits 0 to 6 are the standard methods (Router_Method), bits 7 to 30
// are custom methods in the order they were registered, and bit 31 is `all`, the route that answers
// every method. A mask has one bit per method. Method names are case sensitive, as on the wire.

// MAX_CUSTOM_METHODS is how many method names besides the standard ones one router can hold.
@(private)
MAX_CUSTOM_METHODS :: 24

// MAX_METHOD_NAME is the longest custom method name. It keeps the `allow` text of a 405 short.
@(private)
MAX_METHOD_NAME :: 24

@(private)
FIRST_CUSTOM_BIT :: len(Router_Method)

@(private)
ALL_BIT :: 31

@(private)
BIT_ALL :: u32(1) << ALL_BIT

// ALLOW_BUF_BYTES holds the `allow` text of every method a router can have: the standard names,
// the custom names and a comma and a space between all of them.
@(private)
ALLOW_BUF_BYTES :: 32 + 2 * len(Router_Method) + MAX_CUSTOM_METHODS * (MAX_METHOD_NAME + 2)

// method_mask returns the mask bit of a standard method name, or 0 when the name is not one.
@(private)
method_mask :: #force_inline proc "contextless" (method: string) -> u32 {
	switch len(method) {
	case 3:
		if method[0] == 'G' && method[1] == 'E' && method[2] == 'T' {
			return BIT_GET
		}
		if method[0] == 'P' && method[1] == 'U' && method[2] == 'T' {
			return u32(1) << u32(Router_Method.Put)
		}
	case 4:
		if method[0] == 'P' && method[1] == 'O' && method[2] == 'S' && method[3] == 'T' {
			return u32(1) << u32(Router_Method.Post)
		}
		if method[0] == 'H' && method[1] == 'E' && method[2] == 'A' && method[3] == 'D' {
			return BIT_HEAD
		}
	case 5:
		if method == "PATCH" {
			return u32(1) << u32(Router_Method.Patch)
		}
	case 6:
		if method == "DELETE" {
			return u32(1) << u32(Router_Method.Delete)
		}
	case 7:
		if method == "OPTIONS" {
			return u32(1) << u32(Router_Method.Options)
		}
	}
	return 0
}

// method_mask_valid returns the bits a mask may have in a router with ncustom custom methods.
@(private)
method_mask_valid :: proc "contextless" (ncustom: int) -> u32 {
	return (u32(1) << u32(FIRST_CUSTOM_BIT + ncustom) - 1) | BIT_ALL
}

// method_name_valid tells whether name is an HTTP token of at most MAX_METHOD_NAME bytes.
@(private)
method_name_valid :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > MAX_METHOD_NAME {
		return false
	}
	for c in transmute([]u8)name {
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		case strings.contains_rune("!#$%&'*+-.^_`|~", rune(c)):
		case:
			return false
		}
	}
	return true
}

// router_method_bit returns the bit number of a method name, adding it as a custom method when it is new.
@(private)
router_method_bit :: proc(r: ^Router, name: string) -> (bit: u8, err: Pattern_Error) {
	if m, known := router_method_from_string(name); known {
		return u8(m), .None
	}
	if !method_name_valid(name) {
		return 0, .Bad_Method
	}
	for custom, i in r.customs {
		if custom == name {
			return u8(FIRST_CUSTOM_BIT + i), .None
		}
	}
	if len(r.customs) >= MAX_CUSTOM_METHODS {
		return 0, .Too_Many_Methods
	}
	copy_name, cerr := strings.clone(name, router_allocator(r))
	if cerr != nil {
		return 0, .Out_Of_Memory
	}
	if _, aerr := append(&r.customs, copy_name); aerr != nil {
		delete(copy_name, router_allocator(r))
		return 0, .Out_Of_Memory
	}
	return u8(FIRST_CUSTOM_BIT + len(r.customs) - 1), .None
}

// router_add_method registers a route for any HTTP method name, such as "GET" or "PURGE".
// It returns the definition index, or -1 and the reason the method or pattern was refused.
router_add_method :: proc(r: ^Router, method, pattern: string) -> (index: int, err: Pattern_Error) {
	index = -1 // What or_return leaves in the first result.
	if r == nil {
		return -1, .Out_Of_Memory
	}
	bit := router_method_bit(r, method) or_return
	return router_add_bit(r, bit, pattern)
}

// router_add_all registers a route that answers every method with no route of its own on the path.
router_add_all :: proc(r: ^Router, pattern: string) -> (index: int, err: Pattern_Error) {
	return router_add_bit(r, ALL_BIT, pattern)
}

// custom_method_bit returns the mask bit of a custom method name, or 0 when no route uses it.
@(private)
custom_method_bit :: #force_no_inline proc "contextless" (t: ^Router_Tables, method: string) -> u32 {
	for name, i in t.customs {
		if name == method {
			return u32(1) << u32(FIRST_CUSTOM_BIT + i)
		}
	}
	return 0
}

@(private)
method_bit_name :: proc "contextless" (t: ^Router_Tables, bit: int) -> string {
	if bit < FIRST_CUSTOM_BIT {
		return router_method_name(Router_Method(bit))
	}
	if i := bit - FIRST_CUSTOM_BIT; i < len(t.customs) {
		return t.customs[i]
	}
	return ""
}

// build_allow writes the names of the methods of mask, comma separated, in bit order. A name that
// does not fit is left out together with the ones after it. Bit 31 (`all`) has no name.
@(private)
build_allow :: #force_inline proc "contextless" (t: ^Router_Tables, mask: u32, out: []u8) -> string {
	used := 0
	for i in 0 ..< len(Router_Method) {
		if mask & (u32(1) << u32(i)) == 0 {
			continue
		}
		name := router_method_name(Router_Method(i))
		add := len(name)
		if used > 0 {
			add += 2
		}
		if add > len(out) - used {
			return transmute(string)out[:used]
		}
		if used > 0 {
			out[used] = ','
			out[used + 1] = ' '
			used += 2
		}
		copy(out[used:used + len(name)], name)
		used += len(name)
	}
	if (mask & ~BIT_ALL) >> FIRST_CUSTOM_BIT != 0 {
		used = allow_customs(t, mask, out, used)
	}
	return transmute(string)out[:used]
}

// allow_customs appends the names of the custom methods of mask to out[:used] and returns the new length.
@(private)
allow_customs :: #force_no_inline proc "contextless" (t: ^Router_Tables, mask: u32, out: []u8, used: int) -> int {
	used := used
	for bit in FIRST_CUSTOM_BIT ..< ALL_BIT {
		if mask & (u32(1) << u32(bit)) == 0 {
			continue
		}
		name := method_bit_name(t, bit)
		add := len(name)
		if used > 0 {
			add += 2
		}
		if len(name) == 0 || add > len(out) - used {
			break
		}
		if used > 0 {
			out[used] = ','
			out[used + 1] = ' '
			used += 2
		}
		copy(out[used:used + len(name)], name)
		used += len(name)
	}
	return used
}
