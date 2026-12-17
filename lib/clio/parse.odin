// Declarative command parser. parse_command_into performs zero allocations.
package clio

import "base:runtime"

@(private)
MAX_CHAIN :: 32

@(private)
INLINE_REPEAT :: 4

@(private)
Parse_State :: struct {
	chain:         [MAX_CHAIN]^Command,
	chain_base:    [MAX_CHAIN]int,
	chain_len:     int,
	command:       ^Command,
	lex:           Lexer,
	slots:         []Match_Value,
	slot_count:    int,
	pos_buf:       []string,
	pos_count:     int,
	pos_def:       int,
	subcommand:    string,
	env_fn:        Env_Lookup_Proc,
	env_data:      rawptr,
	allocator:     runtime.Allocator,
}

@(private)
Flag_Lookup :: struct {
	depth:   int,
	index:   int,
	flag:    ^Flag,
	negated: bool,
}

@(private)
parse_state_push_command :: proc(st: ^Parse_State, cmd: ^Command) -> Parse_Error {
	if st.chain_len >= MAX_CHAIN {
		return Parse_Error{kind = .Invalid_Value, name = cmd.name, message = "subcommand nesting too deep"}
	}
	base := st.slot_count
	if base + len(cmd.flags) > len(st.slots) {
		return Parse_Error{kind = .Out_Of_Memory, name = cmd.name, message = "slot buffer too small"}
	}
	for f, i in cmd.flags {
		slot := &st.slots[base + i]
		slot^ = Match_Value{
			kind       = f.kind,
			name       = f.name,
			owner      = cmd,
			flag_index = i,
		}
	}
	st.slot_count = base + len(cmd.flags)
	st.chain[st.chain_len] = cmd
	st.chain_base[st.chain_len] = base
	st.chain_len += 1
	st.command = cmd
	st.pos_def = 0
	return {}
}

@(private)
find_long_flag :: proc(st: ^Parse_State, name: string) -> (lookup: Flag_Lookup, found: bool) {
	for d := st.chain_len - 1; d >= 0; d -= 1 {
		cmd := st.chain[d]
		for i in 0 ..< len(cmd.flags) {
			f := &cmd.flags[i]
			if d != st.chain_len - 1 && !f.global {
				continue
			}
			if f.name == name || name_matches_aliases(name, f.aliases) {
				return Flag_Lookup{depth = d, index = i, flag = f}, true
			}
		}
	}
	if len(name) > 3 && name[0] == 'n' && name[1] == 'o' && name[2] == '-' {
		target := name[3:]
		for d := st.chain_len - 1; d >= 0; d -= 1 {
			cmd := st.chain[d]
			for i in 0 ..< len(cmd.flags) {
				f := &cmd.flags[i]
				if d != st.chain_len - 1 && !f.global {
					continue
				}
				if f.kind == .Bool && (f.name == target || name_matches_aliases(target, f.aliases)) {
					return Flag_Lookup{depth = d, index = i, flag = f, negated = true}, true
				}
			}
		}
	}
	return {}, false
}

@(private)
find_short_flag :: proc(st: ^Parse_State, short: u8) -> (lookup: Flag_Lookup, found: bool) {
	for d := st.chain_len - 1; d >= 0; d -= 1 {
		cmd := st.chain[d]
		for i in 0 ..< len(cmd.flags) {
			f := &cmd.flags[i]
			if d != st.chain_len - 1 && !f.global {
				continue
			}
			if f.short == short {
				return Flag_Lookup{depth = d, index = i, flag = f}, true
			}
		}
	}
	return {}, false
}

@(private)
append_slot_string :: proc(st: ^Parse_State, slot: ^Match_Value, text: string) -> Parse_Error {
	n := len(slot.strings)
	if len(slot.extra_strings) == 0 && n < INLINE_REPEAT {
		slot.inline_strings[n] = text
		slot.strings = slot.inline_strings[:n + 1]
		return {}
	}
	if st.allocator.procedure == nil {
		return Parse_Error{kind = .Out_Of_Memory, name = slot.name, message = "repeated value buffer full"}
	}
	if len(slot.extra_strings) == 0 {
		arr, aerr := make([dynamic]string, 0, 8, st.allocator)
		if aerr != nil {
			return Parse_Error{kind = .Out_Of_Memory, name = slot.name, message = "out of memory"}
		}
		slot.extra_strings = arr
		for i in 0 ..< n {
			_, merr := append(&slot.extra_strings, slot.inline_strings[i])
			if merr != nil {
				return Parse_Error{kind = .Out_Of_Memory, name = slot.name, message = "out of memory"}
			}
		}
	}
	_, aerr := append(&slot.extra_strings, text)
	if aerr != nil {
		return Parse_Error{kind = .Out_Of_Memory, name = slot.name, message = "out of memory"}
	}
	slot.strings = slot.extra_strings[:]
	return {}
}

@(private)
apply_parsed_value :: proc(st: ^Parse_State, slot: ^Match_Value, flag: ^Flag, text: string) -> Parse_Error {
	if len(flag.choices) > 0 && !choice_valid(flag.choices, text) {
		return Parse_Error{
			kind       = .Invalid_Choice,
			name       = flag.name,
			value      = text,
			suggestion = suggest_from_strings(text, flag.choices),
			message    = "invalid choice",
		}
	}
	parsed, ok := parse_scalar(flag.kind, text)
	if !ok {
		return Parse_Error{
			kind    = .Invalid_Value,
			name    = flag.name,
			value   = text,
			message = "invalid value",
		}
	}
	if flag.multiple && flag.kind == .String {
		if err := append_slot_string(st, slot, text); err.kind != .None {
			return err
		}
	}
	slot.raw = text
	slot.int_value = parsed.int_value
	slot.uint_value = parsed.uint_value
	slot.float_value = parsed.float_value
	slot.bool_value = parsed.bool_value
	slot.count = parsed.count
	return {}
}

@(private)
apply_flag_token :: proc(st: ^Parse_State, lookup: Flag_Lookup, tok: Token) -> Parse_Error {
	flag := lookup.flag
	slot := &st.slots[st.chain_base[lookup.depth] + lookup.index]
	if flag.kind == .Count {
		if tok.has_value {
			return Parse_Error{
				kind = .Too_Many_Values, name = flag.name, value = tok.value, message = "unexpected value for flag",
			}
		}
		slot.count += 1
		slot.present = true
		return {}
	}
	if flag.kind == .Bool {
		if tok.has_value {
			return Parse_Error{
				kind = .Too_Many_Values, name = flag.name, value = tok.value, message = "unexpected value for flag",
			}
		}
		slot.bool_value = !lookup.negated
		slot.present = true
		slot.raw = "true" if !lookup.negated else "false"
		return {}
	}
	if lookup.negated {
		return Parse_Error{kind = .Unknown_Flag, name = flag.name, message = "flag cannot be negated"}
	}
	value, ok := lexer_take_value(&st.lex)
	if !ok {
		return Parse_Error{kind = .Missing_Value, name = flag.name, message = "missing value"}
	}
	if err := apply_parsed_value(st, slot, flag, value); err.kind != .None {
		return err
	}
	slot.present = true
	return {}
}

@(private)
parse_short_token :: proc(st: ^Parse_State, tok: Token) -> Parse_Error {
	if len(tok.text) == 0 {
		return Parse_Error{kind = .Unknown_Flag, message = "unknown flag"}
	}
	ch := tok.text[0]
	if ch == 'h' {
		return Parse_Error{kind = .Help_Requested, name = st.command.name, message = "help requested"}
	}
	if ch == 'V' {
		if version := command_version(st.chain[:st.chain_len]); len(version) > 0 {
			return Parse_Error{
				kind = .Version_Requested, name = st.command.name, value = version, message = "version requested",
			}
		}
	}
	lookup, found := find_short_flag(st, ch)
	if !found {
		return Parse_Error{kind = .Unknown_Flag, name = tok.text, message = "unknown flag"}
	}
	return apply_flag_token(st, lookup, tok)
}

@(private)
parse_long_token :: proc(st: ^Parse_State, tok: Token) -> Parse_Error {
	if tok.text == "help" {
		return Parse_Error{kind = .Help_Requested, name = st.command.name, message = "help requested"}
	}
	if tok.text == "version" {
		if version := command_version(st.chain[:st.chain_len]); len(version) > 0 {
			return Parse_Error{
				kind = .Version_Requested, name = st.command.name, value = version, message = "version requested",
			}
		}
	}
	lookup, found := find_long_flag(st, tok.text)
	if !found {
		return Parse_Error{
			kind       = .Unknown_Flag,
			name       = tok.text,
			suggestion = suggest_flag(st, tok.text),
			message    = "unknown flag",
		}
	}
	return apply_flag_token(st, lookup, tok)
}

@(private)
validate_positional_token :: proc(p: ^Positional, text: string) -> Parse_Error {
	if len(p.choices) > 0 && !choice_valid(p.choices, text) {
		return Parse_Error{
			kind       = .Invalid_Choice,
			name       = p.name,
			value      = text,
			suggestion = suggest_from_strings(text, p.choices),
			message    = "invalid choice",
		}
	}
	_, ok := parse_scalar(p.kind, text)
	if !ok {
		return Parse_Error{kind = .Invalid_Value, name = p.name, value = text, message = "invalid value"}
	}
	return {}
}

@(private)
parse_value_token :: proc(st: ^Parse_State, tok: Token) -> Parse_Error {
	cmd := st.command
	if len(cmd.subcommands) > 0 && st.pos_def == 0 && st.pos_count == 0 {
		if sub, _ := find_subcommand(cmd, tok.text); sub != nil {
			if err := parse_state_push_command(st, sub); err.kind != .None {
				return err
			}
			st.subcommand = sub.name
			return {}
		}
		if len(cmd.positionals) == 0 {
			return Parse_Error{
				kind       = .Unknown_Subcommand,
				name       = tok.text,
				suggestion = suggest_subcommand(cmd, tok.text),
				message    = "unknown subcommand",
			}
		}
	}
	if st.pos_def >= len(cmd.positionals) {
		return Parse_Error{
			kind = .Unexpected_Positional, name = tok.text, value = tok.text, message = "unexpected positional argument",
		}
	}
	p := &cmd.positionals[st.pos_def]
	if err := validate_positional_token(p, tok.text); err.kind != .None {
		return err
	}
	if st.pos_count >= len(st.pos_buf) {
		return Parse_Error{kind = .Out_Of_Memory, name = p.name, message = "positional buffer too small"}
	}
	st.pos_buf[st.pos_count] = tok.text
	st.pos_count += 1
	if !p.multiple {
		st.pos_def += 1
	}
	return {}
}

@(private)
parse_token :: proc(st: ^Parse_State, tok: Token) -> Parse_Error {
	switch tok.kind {
	case .Short:
		return parse_short_token(st, tok)
	case .Long:
		return parse_long_token(st, tok)
	case .Value:
		return parse_value_token(st, tok)
	case .End:
		return {}
	}
	return {}
}

@(private)
apply_env_default :: proc(st: ^Parse_State, slot: ^Match_Value, flag: ^Flag) -> Parse_Error {
	if slot.present {
		return {}
	}
	if len(flag.env) > 0 && st.env_fn != nil {
		val, ok := st.env_fn(st.env_data, flag.env)
		if ok {
			if err := apply_parsed_value(st, slot, flag, val); err.kind != .None {
				if err.kind == .Invalid_Value || err.kind == .Invalid_Choice {
					err.message = "invalid environment value"
				}
				return err
			}
			slot.from_env = true
			return {}
		}
	}
	if flag.required {
		return Parse_Error{kind = .Missing_Required, name = flag.name, message = "missing required flag"}
	}
	if len(flag.default_value) > 0 {
		if err := apply_parsed_value(st, slot, flag, flag.default_value); err.kind != .None {
			if err.kind == .Invalid_Value || err.kind == .Invalid_Choice {
				err.message = "invalid default value"
			}
			return err
		}
		slot.from_default = true
	}
	return {}
}

@(private)
parse_finalize :: proc(st: ^Parse_State) -> Parse_Error {
	for d in 0 ..< st.chain_len {
		cmd := st.chain[d]
		base := st.chain_base[d]
		for i in 0 ..< len(cmd.flags) {
			if err := apply_env_default(st, &st.slots[base + i], &cmd.flags[i]); err.kind != .None {
				return err
			}
		}
	}
	cmd := st.command
	for j in 0 ..< len(cmd.positionals) {
		p := &cmd.positionals[j]
		if j < st.pos_count {
			continue
		}
		if p.required {
			return Parse_Error{kind = .Missing_Required, name = p.name, message = "missing required argument"}
		}
		if len(p.default_value) > 0 {
			if err := validate_positional_token(p, p.default_value); err.kind != .None {
				err.message = "invalid default value"
				return err
			}
		}
	}
	if cmd.subcommand_required && len(st.subcommand) == 0 {
		return Parse_Error{
			kind = .Missing_Required, name = "subcommand", message = "missing required subcommand",
		}
	}
	return {}
}

@(private)
parse_run :: proc(st: ^Parse_State) -> Parse_Error {
	for {
		tok, ok := lexer_next(&st.lex)
		if !ok {
			break
		}
		if err := parse_token(st, tok); err.kind != .None {
			return err
		}
	}
	return parse_finalize(st)
}

@(private)
count_flags_recursive :: proc(cmd: ^Command) -> int {
	if cmd == nil {
		return 0
	}
	total := len(cmd.flags)
	for i in 0 ..< len(cmd.subcommands) {
		total += count_flags_recursive(&cmd.subcommands[i])
	}
	return total
}

@(private)
destroy_slot_strings :: proc(slots: []Match_Value, allocator: runtime.Allocator) {
	for &slot in slots {
		if slot.extra_strings != nil {
			delete(slot.extra_strings)
			slot.extra_strings = nil
		}
	}
}

// parse_command parses args using allocator-backed result storage.
@(require_results)
parse_command :: proc(
	cmd: ^Command,
	args: []string,
	env_fn: Env_Lookup_Proc = nil,
	env_data: rawptr = nil,
	allocator := context.allocator,
) -> (Match_Result, Parse_Error) {
	if cmd == nil {
		return Match_Result{}, Parse_Error{kind = .Invalid_Value, message = "nil command"}
	}
	total_flags := count_flags_recursive(cmd)
	slots_full: []Match_Value
	if total_flags > 0 {
		made, serr := make([]Match_Value, total_flags, allocator)
		if serr != nil {
			return Match_Result{}, Parse_Error{kind = .Out_Of_Memory, message = "out of memory"}
		}
		slots_full = made
	}
	pos_buf: []string
	if len(args) > 0 {
		made, perr := make([]string, len(args), allocator)
		if perr != nil {
			if slots_full != nil {
				delete(slots_full, allocator)
			}
			return Match_Result{}, Parse_Error{kind = .Out_Of_Memory, message = "out of memory"}
		}
		pos_buf = made
	}
	st := Parse_State{
		slots     = slots_full,
		pos_buf   = pos_buf,
		env_fn    = env_fn,
		env_data  = env_data,
		allocator = allocator,
		lex       = lexer_init(args),
	}
	err := parse_state_push_command(&st, cmd)
	if err.kind == .None {
		err = parse_run(&st)
	}
	if err.kind != .None {
		destroy_slot_strings(slots_full, allocator)
		if slots_full != nil {
			delete(slots_full, allocator)
		}
		if pos_buf != nil {
			delete(pos_buf, allocator)
		}
		return Match_Result{command = st.command, subcommand = st.subcommand}, err
	}
	return Match_Result{
		command      = st.command,
		subcommand   = st.subcommand,
		values       = slots_full[:st.slot_count],
		positionals  = pos_buf[:st.pos_count],
		owned        = true,
		allocator    = allocator,
		owned_slots  = slots_full,
		owned_pos    = pos_buf,
	}, {}
}

// parse_command_into parses args into caller-provided storage with zero allocations.
@(require_results)
parse_command_into :: proc(
	cmd: ^Command,
	args: []string,
	slots: []Match_Value,
	pos_buf: []string,
	env_fn: Env_Lookup_Proc = nil,
	env_data: rawptr = nil,
) -> (Match_Result, Parse_Error) {
	if cmd == nil {
		return Match_Result{}, Parse_Error{kind = .Invalid_Value, message = "nil command"}
	}
	st := Parse_State{
		slots    = slots,
		pos_buf  = pos_buf,
		env_fn   = env_fn,
		env_data = env_data,
		lex      = lexer_init(args),
	}
	err := parse_state_push_command(&st, cmd)
	if err.kind == .None {
		err = parse_run(&st)
	}
	return Match_Result{
		command     = st.command,
		subcommand  = st.subcommand,
		values      = slots[:st.slot_count],
		positionals = pos_buf[:st.pos_count],
	}, err
}

