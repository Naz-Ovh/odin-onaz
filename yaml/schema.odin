// YAML 1.2 Core Schema scalar type resolution (`!!null`, `!!bool`,
// `!!int`, `!!float`, `!!str`). Leaves YAML 1.1 words like `yes`/`no`
// as plain strings per the YAML 1.2 Core Schema.
package yaml

import "base:runtime"
import "core:math"
import "core:strconv"
import "core:strings"

@(private, require_results)
resolve_scalar :: proc(raw: string, style: Scalar_Style, tag: string, n: ^Node, alloc: runtime.Allocator) -> Error {
	n.style = style
	if tag == "!!str" || tag == "tag:yaml.org,2002:str" {
		return set_node_str(n, raw, alloc)
	}
	if tag == "!!null" || tag == "tag:yaml.org,2002:null" {
		if style == .Plain && is_null_literal(raw) {
			n.kind = .Null
			return {}
		}
		if len(raw) == 0 {
			n.kind = .Null
			return {}
		}
	}
	if style != .Plain && len(tag) == 0 {
		return set_node_str(n, raw, alloc)
	}

	if tag == "!!bool" || tag == "tag:yaml.org,2002:bool" {
		if b, ok := parse_bool_literal(raw); ok {
			n.kind = .Bool
			n.bval = b
			return {}
		}
	}
	if tag == "!!int" || tag == "tag:yaml.org,2002:int" {
		if iv, ok := parse_int_literal(raw); ok {
			n.kind = .Int
			n.ival = iv
			return {}
		}
	}
	if tag == "!!float" || tag == "tag:yaml.org,2002:float" {
		if fv, ok := parse_float_literal(raw); ok {
			n.kind = .Float
			n.fval = fv
			return {}
		}
	}

	if is_null_literal(raw) {
		n.kind = .Null
		return {}
	}
	if b, ok := parse_bool_literal(raw); ok {
		n.kind = .Bool
		n.bval = b
		return {}
	}
	if iv, ok := parse_int_literal(raw); ok {
		n.kind = .Int
		n.ival = iv
		return {}
	}
	if fv, ok := parse_float_literal(raw); ok {
		n.kind = .Float
		n.fval = fv
		return {}
	}
	return set_node_str(n, raw, alloc)
}

@(private = "file", require_results)
set_node_str :: proc(n: ^Node, s: string, alloc: runtime.Allocator) -> Error {
	cloned, err := strings.clone(s, alloc)
	if err != nil {
		return Error{kind = .Alloc_Failed, mark = n.mark, message = "out of memory"}
	}
	n.kind = .String
	n.sval = cloned
	return {}
}

@(private = "file")
is_null_literal :: proc(s: string) -> bool {
	return len(s) == 0 || s == "~" || s == "null" || s == "Null" || s == "NULL"
}

@(private = "file")
parse_bool_literal :: proc(s: string) -> (bool, bool) {
	if s == "true" || s == "True" || s == "TRUE" {
		return true, true
	}
	if s == "false" || s == "False" || s == "FALSE" {
		return false, true
	}
	return false, false
}

@(private = "file")
parse_int_literal :: proc(s: string) -> (i64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	if strings.has_prefix(s, "0x") && len(s) > 2 {
		v, ok := strconv.parse_i64_of_base(s[2:], 16)
		return v, ok
	}
	if strings.has_prefix(s, "0o") && len(s) > 2 {
		v, ok := strconv.parse_i64_of_base(s[2:], 8)
		return v, ok
	}
	start := 1 if (s[0] == '+' || s[0] == '-') else 0
	if start >= len(s) {
		return 0, false
	}
	for i in start ..< len(s) {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	v, ok := strconv.parse_i64_of_base(s, 10)
	return v, ok
}

@(private = "file")
parse_float_literal :: proc(s: string) -> (f64, bool) {
	if s == ".nan" || s == ".NaN" || s == ".NAN" {
		return math.nan_f64(), true
	}
	if s == ".inf" || s == ".Inf" || s == ".INF" || s == "+.inf" || s == "+.Inf" || s == "+.INF" {
		return math.inf_f64(1), true
	}
	if s == "-.inf" || s == "-.Inf" || s == "-.INF" {
		return math.inf_f64(-1), true
	}
	if !is_valid_float_chars(s) {
		return 0, false
	}
	v, ok := strconv.parse_f64(s)
	return v, ok
}

@(private = "file")
is_valid_float_chars :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	i := 0
	if s[i] == '+' || s[i] == '-' {
		i += 1
	}
	has_digits := false
	has_dot := false
	has_exp := false
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		has_digits = true
		i += 1
	}
	if i < len(s) && s[i] == '.' {
		has_dot = true
		i += 1
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			has_digits = true
			i += 1
		}
	}
	if !has_digits {
		return false
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		has_exp = true
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		exp_digits := false
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			exp_digits = true
			i += 1
		}
		if !exp_digits {
			return false
		}
	}
	return i == len(s) && (has_dot || has_exp)
}
