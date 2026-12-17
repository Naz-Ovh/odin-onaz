// Layer 1 zero-allocation sans-I/O step-pipe runners.
package valo

import "core:math"

// Pipe_Error carries a failed step code, custom message and numeric limits.
Pipe_Error :: struct {
	code:         Code,
	message:      string,
	limit_i64:    i64,
	limit_hi_i64: i64,
	limit_u64:    u64,
	limit_hi_u64: u64,
	limit_f64:    f64,
	limit_hi_f64: f64,
}

@(private, require_results)
run_str_action :: proc(step: Str_Action, cur: string, scratch: []u8) -> (out: string, err: Pipe_Error) {
	switch step {
	case .Required:
		if len(cur) == 0 { err.code = .Required }
	case .Non_Empty:
		if len(cur) == 0 { err.code = .Too_Short }
	case .Email:
		if !is_email(cur) { err.code = .Invalid_Email }
	case .Url:
		if !is_url(cur) { err.code = .Invalid_Url }
	case .Uuid:
		if !is_uuid(cur) { err.code = .Invalid_Uuid }
	case .Ipv4:
		if !is_ipv4(cur) { err.code = .Invalid_Ipv4 }
	case .Ipv6:
		if !is_ipv6(cur) { err.code = .Invalid_Ipv6 }
	case .Date_Iso:
		if !is_date_iso(cur) { err.code = .Invalid_Date }
	case .Rfc3339:
		if !is_rfc3339(cur) { err.code = .Invalid_Datetime }
	case .Slug:
		if !is_slug(cur) { err.code = .Invalid_Slug }
	case .Semver:
		if !is_semver(cur) { err.code = .Invalid_Semver }
	case .Hex:
		if !is_hex(cur) { err.code = .Invalid_Hex }
	case .Digits:
		if !is_digits(cur) { err.code = .Invalid_Digits }
	case .Alpha:
		if !is_alpha(cur) { err.code = .Invalid_Alpha }
	case .Alnum:
		if !is_alnum(cur) { err.code = .Invalid_Alnum }
	case .Trim:
		return trim(cur), {}
	case .Lower:
		lower, ok := to_lower_into(cur, scratch)
		if !ok { return cur, Pipe_Error{code = .Scratch_Too_Small} }
		return lower, {}
	case .Upper:
		upper, ok := to_upper_into(cur, scratch)
		if !ok { return cur, Pipe_Error{code = .Scratch_Too_Small} }
		return upper, {}
	case .Optional, .Nullable:
	}
	return cur, err
}

// run_str_pipe executes string steps left-to-right until the first failure.
@(require_results)
run_str_pipe :: proc(
	val: string,
	steps: []Str_Step,
	scratch: []u8 = nil,
	flags: Option_Flags = {},
) -> (out: string, err: Pipe_Error) {
	cur := val
	for i := 0; i < len(steps); i += 1 {
		err = {}
		step_msg := ""
		switch s in steps[i] {
		case Step_Msg, Type_Msg:
			continue
		case Required_Msg:
			if len(cur) == 0 { err.code = .Required }
			step_msg = s.msg
		case Email_Msg:
			if !is_email(cur) { err.code = .Invalid_Email }
			step_msg = s.msg
		case Url_Msg:
			if !is_url(cur) { err.code = .Invalid_Url }
			step_msg = s.msg
		case Uuid_Msg:
			if !is_uuid(cur) { err.code = .Invalid_Uuid }
			step_msg = s.msg
		case Str_Action:
			next, act_err := run_str_action(s, cur, scratch)
			if act_err.code != .None { err = act_err } else { cur = next }
		case Min_I64:
			n := (.Rune_Len in flags) ? rune_len(cur) : len(cur)
			if i64(n) < s.value {
				err.code = .Too_Short
				err.limit_i64 = s.value
			}
			step_msg = s.msg
		case Max_I64:
			n := (.Rune_Len in flags) ? rune_len(cur) : len(cur)
			if i64(n) > s.value {
				err.code = .Too_Long
				err.limit_i64 = s.value
			}
			step_msg = s.msg
		case Range_I64:
			n := (.Rune_Len in flags) ? rune_len(cur) : len(cur)
			if i64(n) < s.min || i64(n) > s.max {
				err.code = .Range
				err.limit_i64 = s.min
				err.limit_hi_i64 = s.max
			}
			step_msg = s.msg
		case Exact_Len:
			n := (.Rune_Len in flags) ? rune_len(cur) : len(cur)
			if n != s.value {
				err.code = .Exact_Len
				err.limit_i64 = i64(s.value)
			}
			step_msg = s.msg
		case Prefix:
			if !has_prefix_str(cur, s.value) { err.code = .Prefix }
			step_msg = s.msg
		case Suffix:
			if !has_suffix_str(cur, s.value) { err.code = .Suffix }
			step_msg = s.msg
		case Contains:
			if !contains_str(cur, s.value) { err.code = .Contains }
			step_msg = s.msg
		case One_Of:
			found := false
			for choice in s.choices {
				if cur == choice {
					found = true
					break
				}
			}
			if !found { err.code = .Not_In_Choices }
			step_msg = s.msg
		case Default_Str:
		case Check_Str:
			if s.fn != nil && !s.fn(cur) { err.code = .Custom }
			step_msg = s.msg
		}
		if err.code != .None {
			str_fail(steps, i, step_msg, &err)
			return cur, err
		}
	}
	return cur, Pipe_Error{}
}

// run_i64_pipe executes signed integer steps left-to-right until the first failure.
@(require_results)
run_i64_pipe :: proc(val: i64, steps: []Int_Step) -> Pipe_Error {
	err: Pipe_Error
	for i := 0; i < len(steps); i += 1 {
		err = {}
		step_msg := ""
		switch s in steps[i] {
		case Step_Msg, Type_Msg, Required_Msg:
			continue
		case Int_Action:
			switch s {
			case .Required, .Optional, .Nullable:
			case .Positive:
				if val <= 0 {
					err.code = .Min
					err.limit_i64 = 1
				}
			case .Non_Negative:
				if val < 0 {
					err.code = .Min
					err.limit_i64 = 0
				}
			case .Negative:
				if val >= 0 {
					err.code = .Max
					err.limit_i64 = -1
				}
			}
		case Min_I64:
			if val < s.value {
				err.code = .Min
				err.limit_i64 = s.value
			}
			step_msg = s.msg
		case Max_I64:
			if val > s.value {
				err.code = .Max
				err.limit_i64 = s.value
			}
			step_msg = s.msg
		case Range_I64:
			if val < s.min || val > s.max {
				err.code = .Range
				err.limit_i64 = s.min
				err.limit_hi_i64 = s.max
			}
			step_msg = s.msg
		case Gt_I64:
			if !(val > s.value) {
				err.code = .Gt
				err.limit_i64 = s.value
			}
			step_msg = s.msg
		case Lt_I64:
			if !(val < s.value) {
				err.code = .Lt
				err.limit_i64 = s.value
			}
			step_msg = s.msg
		case Multiple_Of_I64:
			if s.value == 0 || (s.value != -1 && val % s.value != 0) {
				err.code = .Multiple_Of
				err.limit_i64 = s.value
			}
			step_msg = s.msg
		case Default_I64:
		case Check_I64:
			if s.fn != nil && !s.fn(val) {
				err.code = .Custom
			}
			step_msg = s.msg
		}
		if err.code != .None {
			int_fail(steps, i, step_msg, &err)
			return err
		}
	}
	return err
}

@(private, require_results)
uint_step_eval :: proc(val: u64, step: Uint_Step) -> (err: Pipe_Error, step_msg: string, skip: bool) {
	switch s in step {
	case Step_Msg, Type_Msg, Required_Msg:
		return {}, "", true
	case Uint_Action:
		err = uint_action_error(s, val)
	case Min_I64:
		if s.value > 0 && val < u64(s.value) {
			err.code = .Min
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Max_I64:
		fail := s.value < 0
		if !fail {
			fail = val > u64(s.value)
		}
		if fail {
			err.code = .Max
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Range_I64:
		fail := s.max < 0
		if !fail {
			fail = val > u64(s.max) || (s.min > 0 && val < u64(s.min))
		}
		if fail {
			err.code = .Range
			err.limit_i64 = s.min
			err.limit_hi_i64 = s.max
		}
		step_msg = s.msg
	case Gt_I64:
		if s.value >= 0 && val <= u64(s.value) {
			err.code = .Gt
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Lt_I64:
		fail := s.value <= 0
		if !fail {
			fail = val >= u64(s.value)
		}
		if fail {
			err.code = .Lt
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Multiple_Of_I64:
		fail := s.value == 0
		if !fail {
			mag: u64
			if s.value < 0 {
				mag = u64(-(s.value + 1)) + 1
			} else {
				mag = u64(s.value)
			}
			fail = mag != 1 && val % mag != 0
		}
		if fail {
			err.code = .Multiple_Of
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Min_U64:
		if val < s.value {
			err.code = .Min
			err.limit_u64 = s.value
		}
		step_msg = s.msg
	case Max_U64:
		if val > s.value {
			err.code = .Max
			err.limit_u64 = s.value
		}
		step_msg = s.msg
	case Range_U64:
		if val < s.min || val > s.max {
			err.code = .Range
			err.limit_u64 = s.min
			err.limit_hi_u64 = s.max
		}
		step_msg = s.msg
	case Default_I64, Default_U64:
	case Check_U64:
		if s.fn != nil && !s.fn(val) {
			err.code = .Custom
		}
		step_msg = s.msg
	}
	return
}

// run_u64_pipe executes unsigned integer steps left-to-right until the first failure.
@(require_results)
run_u64_pipe :: proc(val: u64, steps: []Uint_Step) -> Pipe_Error {
	for i := 0; i < len(steps); i += 1 {
		err, step_msg, skip := uint_step_eval(val, steps[i])
		if skip {
			continue
		}
		if err.code != .None {
			uint_fail(steps, i, step_msg, &err)
			return err
		}
	}
	return {}
}

@(private, require_results)
float_step_eval :: proc(val: f64, step: Float_Step) -> (err: Pipe_Error, step_msg: string, skip: bool) {
	switch s in step {
	case Step_Msg, Type_Msg, Required_Msg:
		return {}, "", true
	case Float_Action:
		err = float_action_error(s, val)
	case Min_I64:
		if val < f64(s.value) {
			err.code = .Min
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Max_I64:
		if val > f64(s.value) {
			err.code = .Max
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Range_I64:
		if val < f64(s.min) || val > f64(s.max) {
			err.code = .Range
			err.limit_i64 = s.min
			err.limit_hi_i64 = s.max
		}
		step_msg = s.msg
	case Gt_I64:
		if !(val > f64(s.value)) {
			err.code = .Gt
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Lt_I64:
		if !(val < f64(s.value)) {
			err.code = .Lt
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Multiple_Of_I64:
		fail := s.value == 0
		if !fail {
			fail = math.mod(val, f64(s.value)) != 0
		}
		if fail {
			err.code = .Multiple_Of
			err.limit_i64 = s.value
		}
		step_msg = s.msg
	case Min_F64:
		if val < s.value {
			err.code = .Min
			err.limit_f64 = s.value
		}
		step_msg = s.msg
	case Max_F64:
		if val > s.value {
			err.code = .Max
			err.limit_f64 = s.value
		}
		step_msg = s.msg
	case Range_F64:
		if val < s.min || val > s.max {
			err.code = .Range
			err.limit_f64 = s.min
			err.limit_hi_f64 = s.max
		}
		step_msg = s.msg
	case Gt_F64:
		if !(val > s.value) {
			err.code = .Gt
			err.limit_f64 = s.value
		}
		step_msg = s.msg
	case Lt_F64:
		if !(val < s.value) {
			err.code = .Lt
			err.limit_f64 = s.value
		}
		step_msg = s.msg
	case Default_I64, Default_F64:
	case Check_F64:
		if s.fn != nil && !s.fn(val) {
			err.code = .Custom
		}
		step_msg = s.msg
	}
	return
}

// run_f64_pipe executes float steps left-to-right until the first failure.
@(require_results)
run_f64_pipe :: proc(val: f64, steps: []Float_Step) -> Pipe_Error {
	for i := 0; i < len(steps); i += 1 {
		err, step_msg, skip := float_step_eval(val, steps[i])
		if skip {
			continue
		}
		if err.code != .None {
			float_fail(steps, i, step_msg, &err)
			return err
		}
	}
	return {}
}

// run_bool_pipe executes boolean steps left-to-right until the first failure.
@(require_results)
run_bool_pipe :: proc(val: bool, steps: []Bool_Step) -> Pipe_Error {
	err: Pipe_Error
	for i := 0; i < len(steps); i += 1 {
		err = {}
		step_msg := ""
		switch s in steps[i] {
		case Step_Msg, Type_Msg, Required_Msg:
			continue
		case Bool_Action:
			switch s {
			case .Required, .Optional, .Nullable:
			case .Must_Be_True:
				if !val {
					err.code = .Must_Be_True
				}
			case .Must_Be_False:
				if val {
					err.code = .Must_Be_False
				}
			}
		case Default_Bool:
		case Check_Bool:
			if s.fn != nil && !s.fn(val) {
				err.code = .Custom
			}
			step_msg = s.msg
		}
		if err.code != .None {
			bool_fail(steps, i, step_msg, &err)
			return err
		}
	}
	return err
}
