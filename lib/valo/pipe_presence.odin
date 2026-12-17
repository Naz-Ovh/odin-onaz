// Package-internal field presence inspection shared by validation and parsing.
package valo

@(private, require_results)
presence_required_msg :: proc(steps: []$T, i: int) -> string {
	msg := ""
	if i + 1 >= len(steps) {
		return msg
	}
	if m, ok := steps[i + 1].(Required_Msg); ok && len(m.msg) > 0 {
		msg = m.msg
	}
	if m, ok := steps[i + 1].(Step_Msg); ok && len(m.msg) > 0 {
		msg = m.msg
	}
	return msg
}

@(private, require_results)
presence_str_steps :: proc(steps: []Str_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Str_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_int_steps :: proc(steps: []Int_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Int_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_uint_steps :: proc(steps: []Uint_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Uint_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_float_steps :: proc(steps: []Float_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Float_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_bool_steps :: proc(steps: []Bool_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Bool_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_str_array_steps :: proc(steps: []Str_Array_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Array_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_int_array_steps :: proc(steps: []Int_Array_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Array_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_uint_array_steps :: proc(steps: []Uint_Array_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Array_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_float_array_steps :: proc(steps: []Float_Array_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Array_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_bool_array_steps :: proc(steps: []Bool_Array_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Array_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_object_steps :: proc(steps: []Object_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Object_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

@(private, require_results)
presence_array_of_steps :: proc(steps: []Array_Step) -> (is_required, is_nullable: bool, req_msg, type_msg: string) {
	for i := 0; i < len(steps); i += 1 {
		#partial switch s in steps[i] {
		case Array_Action:
			if s == .Required {
				is_required = true
				req_msg = presence_required_msg(steps, i)
			} else if s == .Nullable {
				is_nullable = true
			}
		case Type_Msg:
			if len(s.msg) > 0 {
				type_msg = s.msg
			}
		case:
		}
	}
	return
}

// field_type_msg returns the custom wrong-type message for f, if any.
@(private, require_results)
field_type_msg :: proc(f: ^Field) -> string {
	if f == nil {
		return ""
	}
	_, _, _, type_msg := field_presence(f)
	return type_msg
}

// field_presence extracts required, nullable and message metadata from a field spec.
@(private, require_results)
field_presence :: proc(f: ^Field) -> (is_required: bool, is_nullable: bool, req_msg: string, type_msg: string) {
	if f == nil {
		return
	}
	switch &spec in f.spec {
	case Str_Spec:
		return presence_str_steps(spec.steps.data[:spec.steps.len])
	case Int_Spec:
		return presence_int_steps(spec.steps.data[:spec.steps.len])
	case Uint_Spec:
		return presence_uint_steps(spec.steps.data[:spec.steps.len])
	case Float_Spec:
		return presence_float_steps(spec.steps.data[:spec.steps.len])
	case Bool_Spec:
		return presence_bool_steps(spec.steps.data[:spec.steps.len])
	case Str_Array_Spec:
		return presence_str_array_steps(spec.steps.data[:spec.steps.len])
	case Int_Array_Spec:
		return presence_int_array_steps(spec.steps.data[:spec.steps.len])
	case Uint_Array_Spec:
		return presence_uint_array_steps(spec.steps.data[:spec.steps.len])
	case Float_Array_Spec:
		return presence_float_array_steps(spec.steps.data[:spec.steps.len])
	case Bool_Array_Spec:
		return presence_bool_array_steps(spec.steps.data[:spec.steps.len])
	case Object_Spec:
		return presence_object_steps(spec.steps.data[:spec.steps.len])
	case Array_Of_Spec:
		return presence_array_of_steps(spec.steps.data[:spec.steps.len])
	}
	return
}
