// Integer rules for signed and unsigned targets: read the steps, then write the schema.
package schema_export

import "core:container/small_array"
import "onaz:valo"

// Mults lists the factors of `multipleOf` rules as magnitudes; all of them must hold.
Mults :: struct {
	vals: [MAX_RULES]u64,
	n:    int,
}

// Int_Info collects what the steps of one integer pipe say.
Int_Info :: struct {
	lo:          i128,
	hi:          i128,
	width_lo:    i128,
	width_hi:    i128,
	format:      string,
	mults:       Mults,
	has_default: bool,
	default:     i128,
	pres:        Presence,
}

// int_info_init starts with the limits of the target width.
int_info_init :: proc(kind: valo.Target_Kind) -> Int_Info {
	bits: uint
	signed := false
	#partial switch kind {
	case .I8:
		bits, signed = 8, true
	case .I16:
		bits, signed = 16, true
	case .I32:
		bits, signed = 32, true
	case .I64:
		bits, signed = 64, true
	case .Int:
		bits, signed = size_of(int) * 8, true
	case .U8:
		bits = 8
	case .U16:
		bits = 16
	case .U32:
		bits = 32
	case .U64:
		bits = 64
	case .Uint:
		bits = size_of(uint) * 8
	}
	info: Int_Info
	if signed {
		info.width_lo = -(i128(1) << (bits - 1))
		info.width_hi = (i128(1) << (bits - 1)) - 1
	} else {
		info.width_hi = (i128(1) << bits) - 1
	}
	if bits == 64 {
		info.format = "int64" if signed else "uint64"
	}
	info.lo, info.hi = info.width_lo, info.width_hi
	return info
}

// int_min raises the lower limit.
int_min :: proc(info: ^Int_Info, v: i128) {
	info.lo = max(info.lo, v)
}

// int_max lowers the upper limit.
int_max :: proc(info: ^Int_Info, v: i128) {
	info.hi = min(info.hi, v)
}

// int_never makes the limits contradict each other, so no integer passes.
int_never :: proc(info: ^Int_Info) {
	info.lo, info.hi = 1, 0
}

// mults_add adds a factor once. A zero factor never divides anything.
mults_add :: proc(m: ^Mults, mag: u64) -> bool {
	for i in 0 ..< m.n {
		if m.vals[i] == mag {
			return true
		}
	}
	if m.n == MAX_RULES {
		return false
	}
	m.vals[m.n] = mag
	m.n += 1
	return true
}

// magnitude returns the absolute value of v as an unsigned number.
magnitude :: proc "contextless" (v: i64) -> u64 {
	if v < 0 {
		return u64(-(v + 1)) + 1
	}
	return u64(v)
}

// int_factor adds a `multipleOf` step; zero or a full list is reported.
int_factor :: proc(s: ^State, info: ^Int_Info, v: i64) {
	if v == 0 {
		int_never(info)
		return
	}
	if !mults_add(&info.mults, magnitude(v)) {
		add_gap(s, GAP_TOO_MANY)
	}
}

// int_default keeps the first default.
int_default :: proc(info: ^Int_Info, v: i128) {
	if !info.has_default {
		info.has_default = true
		info.default = v
	}
}

// write_int_field writes a signed integer field and returns its key rules.
write_int_field :: proc(s: ^State, kind: valo.Target_Kind, spec: ^valo.Int_Spec) -> Presence {
	info := int_info_init(kind)
	analyze_int(s, small_array.slice(&spec.steps), &info)
	render_int(s, &info, true)
	return Presence{required = info.pres.required && !info.has_default, nullable = info.pres.nullable}
}

// write_uint_field writes an unsigned integer field and returns its key rules.
write_uint_field :: proc(s: ^State, kind: valo.Target_Kind, spec: ^valo.Uint_Spec) -> Presence {
	info := int_info_init(kind)
	analyze_uint(s, small_array.slice(&spec.steps), &info)
	render_int(s, &info, true)
	return Presence{required = info.pres.required && !info.has_default, nullable = info.pres.nullable}
}

// analyze_int reads signed integer steps.
analyze_int :: proc(s: ^State, steps: []valo.Int_Step, info: ^Int_Info) {
	for step in steps {
		switch st in step {
		case valo.Int_Action:
			switch st {
			case .Required:
				info.pres.required = true
			case .Optional:
			case .Nullable:
				info.pres.nullable = true
			case .Positive:
				int_min(info, 1)
			case .Non_Negative:
				int_min(info, 0)
			case .Negative:
				int_max(info, -1)
			}
		case valo.Step_Msg, valo.Type_Msg:
		case valo.Required_Msg:
			info.pres.required = true
		case valo.Min_I64:
			int_min(info, i128(st.value))
		case valo.Max_I64:
			int_max(info, i128(st.value))
		case valo.Range_I64:
			int_min(info, i128(st.min))
			int_max(info, i128(st.max))
		case valo.Gt_I64:
			int_min(info, i128(st.value) + 1)
		case valo.Lt_I64:
			int_max(info, i128(st.value) - 1)
		case valo.Multiple_Of_I64:
			int_factor(s, info, st.value)
		case valo.Default_I64:
			int_default(info, i128(st.value))
		case valo.Check_I64:
			add_gap(s, GAP_CHECK)
		}
	}
}

// analyze_uint reads unsigned integer steps. Signed limits are read as plain numbers.
analyze_uint :: proc(s: ^State, steps: []valo.Uint_Step, info: ^Int_Info) {
	for step in steps {
		switch st in step {
		case valo.Uint_Action:
			switch st {
			case .Required:
				info.pres.required = true
			case .Optional:
			case .Nullable:
				info.pres.nullable = true
			case .Positive:
				int_min(info, 1)
			}
		case valo.Step_Msg, valo.Type_Msg:
		case valo.Required_Msg:
			info.pres.required = true
		case valo.Min_I64:
			int_min(info, i128(st.value))
		case valo.Max_I64:
			int_max(info, i128(st.value))
		case valo.Range_I64:
			int_min(info, i128(st.min))
			int_max(info, i128(st.max))
		case valo.Gt_I64:
			int_min(info, i128(st.value) + 1)
		case valo.Lt_I64:
			int_max(info, i128(st.value) - 1)
		case valo.Multiple_Of_I64:
			int_factor(s, info, st.value)
		case valo.Min_U64:
			int_min(info, i128(st.value))
		case valo.Max_U64:
			int_max(info, i128(st.value))
		case valo.Range_U64:
			int_min(info, i128(st.min))
			int_max(info, i128(st.max))
		case valo.Default_I64:
			int_default(info, i128(st.value))
		case valo.Default_U64:
			int_default(info, i128(st.value))
		case valo.Check_U64:
			add_gap(s, GAP_CHECK)
		}
	}
}

// render_int writes the schema object of an integer pipe.
render_int :: proc(s: ^State, info: ^Int_Info, with_default: bool) {
	first := true
	put_byte(s, '{')
	put_type_kw(s, &first, "integer", info.pres.nullable)
	if len(info.format) > 0 {
		put_key(s, &first, "format")
		put_json_string(s, info.format)
	}
	put_key(s, &first, "minimum")
	put_i128(s, info.lo)
	put_key(s, &first, "maximum")
	put_i128(s, info.hi)
	put_mults(s, &first, &info.mults, false)
	if with_default && info.has_default {
		if info.default >= info.width_lo && info.default <= info.width_hi {
			put_key(s, &first, "default")
			put_i128(s, info.default)
		} else {
			add_gap(s, GAP_DEFAULT)
		}
	}
	put_byte(s, '}')
}

// put_mults writes the first factor as `multipleOf` and the others in `allOf`.
put_mults :: proc(s: ^State, first: ^bool, m: ^Mults, as_float: bool) {
	if m.n == 0 {
		return
	}
	put_key(s, first, "multipleOf")
	put_factor(s, m.vals[0], as_float)
	if m.n > 1 {
		put_key(s, first, "allOf")
		put_byte(s, '[')
		for i in 1 ..< m.n {
			if i > 1 {
				put_byte(s, ',')
			}
			put(s, `{"multipleOf":`)
			put_factor(s, m.vals[i], as_float)
			put_byte(s, '}')
		}
		put_byte(s, ']')
	}
}

// put_factor writes a factor as an exact integer, or as a float for float rules.
put_factor :: proc(s: ^State, mag: u64, as_float: bool) {
	if as_float {
		put_f64(s, f64(mag))
		return
	}
	put_i128(s, i128(mag))
}
