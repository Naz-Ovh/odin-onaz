// Float rules: read the steps, then write the schema.
package schema_export

import "core:container/small_array"
import "onaz:valo"

// Fbound is one limit of a float; `exclusive` means the value itself is not allowed.
Fbound :: struct {
	set:       bool,
	value:     f64,
	exclusive: bool,
}

// Float_Info collects what the steps of one float pipe say.
Float_Info :: struct {
	lo:          Fbound,
	hi:          Fbound,
	mults:       Mults,
	has_default: bool,
	default:     f64,
	pres:        Presence,
}

// write_float_field writes a float field and returns its key rules.
write_float_field :: proc(s: ^State, spec: ^valo.Float_Spec) -> Presence {
	info: Float_Info
	analyze_float(s, small_array.slice(&spec.steps), &info)
	render_float(s, &info, true)
	return Presence{required = info.pres.required && !info.has_default, nullable = info.pres.nullable}
}

// float_never makes the limits contradict each other, so no number passes.
float_never :: proc(info: ^Float_Info) {
	info.lo = Fbound{set = true, value = 1}
	info.hi = Fbound{set = true, value = 0}
}

// float_lower keeps the tighter lower limit. A limit that is NaN or infinite is read as
// valo reads it: NaN never fails an inclusive check and always fails an exclusive one.
float_lower :: proc(info: ^Float_Info, v: f64, exclusive: bool) {
	switch {
	case v != v:
		if exclusive {
			float_never(info)
		}
	case v > max(f64):
		float_never(info)
	case v < -max(f64):
	case:
		b := &info.lo
		if !b.set || v > b.value || (v == b.value && exclusive && !b.exclusive) {
			b^ = Fbound{set = true, value = v, exclusive = exclusive}
		}
	}
}

// float_upper keeps the tighter upper limit; see `float_lower`.
float_upper :: proc(info: ^Float_Info, v: f64, exclusive: bool) {
	switch {
	case v != v:
		if exclusive {
			float_never(info)
		}
	case v < -max(f64):
		float_never(info)
	case v > max(f64):
	case:
		b := &info.hi
		if !b.set || v < b.value || (v == b.value && exclusive && !b.exclusive) {
			b^ = Fbound{set = true, value = v, exclusive = exclusive}
		}
	}
}

// float_factor adds a `multipleOf` step; zero or a full list is reported.
float_factor :: proc(s: ^State, info: ^Float_Info, v: i64) {
	if v == 0 {
		float_never(info)
		return
	}
	if !mults_add(&info.mults, magnitude(v)) {
		add_gap(s, GAP_TOO_MANY)
	}
}

// float_default keeps the first default.
float_default :: proc(info: ^Float_Info, v: f64) {
	if !info.has_default {
		info.has_default = true
		info.default = v
	}
}

// analyze_float reads float steps. Signed integer limits are read as floats.
analyze_float :: proc(s: ^State, steps: []valo.Float_Step, info: ^Float_Info) {
	for step in steps {
		switch st in step {
		case valo.Float_Action:
			switch st {
			case .Required:
				info.pres.required = true
			case .Optional:
			case .Nullable:
				info.pres.nullable = true
			case .Finite:
				// A JSON number is always finite.
			case .Positive:
				float_lower(info, 0, true)
			case .Non_Negative:
				float_lower(info, 0, false)
			case .Negative:
				float_upper(info, 0, true)
			}
		case valo.Step_Msg, valo.Type_Msg:
		case valo.Required_Msg:
			info.pres.required = true
		case valo.Min_I64:
			float_lower(info, f64(st.value), false)
		case valo.Max_I64:
			float_upper(info, f64(st.value), false)
		case valo.Range_I64:
			float_lower(info, f64(st.min), false)
			float_upper(info, f64(st.max), false)
		case valo.Gt_I64:
			float_lower(info, f64(st.value), true)
		case valo.Lt_I64:
			float_upper(info, f64(st.value), true)
		case valo.Multiple_Of_I64:
			float_factor(s, info, st.value)
		case valo.Min_F64:
			float_lower(info, st.value, false)
		case valo.Max_F64:
			float_upper(info, st.value, false)
		case valo.Range_F64:
			float_lower(info, st.min, false)
			float_upper(info, st.max, false)
		case valo.Gt_F64:
			float_lower(info, st.value, true)
		case valo.Lt_F64:
			float_upper(info, st.value, true)
		case valo.Default_I64:
			float_default(info, f64(st.value))
		case valo.Default_F64:
			float_default(info, st.value)
		case valo.Check_F64:
			add_gap(s, GAP_CHECK)
		}
	}
}

// render_float writes the schema object of a float pipe.
render_float :: proc(s: ^State, info: ^Float_Info, with_default: bool) {
	first := true
	put_byte(s, '{')
	put_type_kw(s, &first, "number", info.pres.nullable)
	if info.lo.set {
		put_key(s, &first, "exclusiveMinimum" if info.lo.exclusive else "minimum")
		put_f64(s, info.lo.value)
	}
	if info.hi.set {
		put_key(s, &first, "exclusiveMaximum" if info.hi.exclusive else "maximum")
		put_f64(s, info.hi.value)
	}
	put_mults(s, &first, &info.mults, true)
	if with_default && info.has_default {
		if is_finite(info.default) {
			put_key(s, &first, "default")
			put_f64(s, info.default)
		} else {
			add_gap(s, GAP_DEFAULT)
		}
	}
	put_byte(s, '}')
}
