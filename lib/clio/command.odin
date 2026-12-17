// Declarative flat command tables for clio.
package clio

// Value_Kind controls parsing and storage for a flag or positional value.
Value_Kind :: enum u8 {
	Bool,
	Int,
	Uint,
	Float,
	String,
	Count,
}

// Flag declares one command-line option. Bool flags accept --no-name negation.
Flag :: struct {
	name:          string,
	short:         u8,
	kind:          Value_Kind,
	help:          string,
	value_name:    string,
	default_value: string,
	env:           string,
	choices:       []string,
	aliases:       []string,
	required:      bool,
	global:        bool,
	multiple:      bool,
	hidden:        bool,
}

// Positional declares one positional argument in declaration order.
Positional :: struct {
	name:          string,
	kind:          Value_Kind,
	help:          string,
	value_name:    string,
	default_value: string,
	choices:       []string,
	required:      bool,
	multiple:      bool,
	hidden:        bool,
}

// Command describes an option parser node, optionally with nested subcommands.
Command :: struct {
	name:                string,
	version:             string,
	about:               string,
	flags:               []Flag,
	positionals:         []Positional,
	subcommands:         []Command,
	aliases:             []string,
	subcommand_required: bool,
	hidden:              bool,
}

@(private)
flag_takes_value :: proc(f: ^Flag) -> bool {
	return f.kind != .Bool && f.kind != .Count
}

@(private)
positional_value_name :: proc(p: ^Positional) -> string {
	if len(p.value_name) > 0 {
		return p.value_name
	}
	return p.name
}

@(private)
flag_value_name :: proc(f: ^Flag) -> string {
	if len(f.value_name) > 0 {
		return f.value_name
	}
	return "VALUE"
}

@(private)
name_matches_aliases :: proc(name: string, aliases: []string) -> bool {
	for a in aliases {
		if a == name {
			return true
		}
	}
	return false
}

@(private)
find_subcommand :: proc(cmd: ^Command, name: string) -> (^Command, int) {
	if cmd == nil {
		return nil, -1
	}
	for sub, i in cmd.subcommands {
		if sub.name == name || name_matches_aliases(name, sub.aliases) {
			return &cmd.subcommands[i], i
		}
	}
	return nil, -1
}

@(private)
find_subcommand_index :: proc(cmd: ^Command, name: string) -> int {
	sub, index := find_subcommand(cmd, name)
	_ = sub
	return index
}

@(private)
command_version :: proc(chain: []^Command) -> string {
	for i := len(chain) - 1; i >= 0; i -= 1 {
		if len(chain[i].version) > 0 {
			return chain[i].version
		}
	}
	return ""
}

@(private)
update_suggestion :: proc(name, candidate: string, best: ^string, best_dist: ^int) {
	d := damerau_levenshtein_bounded(name, candidate, 2)
	if d < best_dist^ {
		best_dist^ = d
		best^ = candidate
	}
}

@(private)
suggest_flag :: proc(st: ^Parse_State, name: string) -> string {
	best := ""
	best_dist := 3
	for d := st.chain_len - 1; d >= 0; d -= 1 {
		cmd := st.chain[d]
		for f in cmd.flags {
			if d != st.chain_len - 1 && !f.global {
				continue
			}
			update_suggestion(name, f.name, &best, &best_dist)
			for a in f.aliases {
				update_suggestion(name, a, &best, &best_dist)
			}
		}
	}
	return best
}

@(private)
suggest_subcommand :: proc(cmd: ^Command, name: string) -> string {
	best := ""
	best_dist := 3
	for sub in cmd.subcommands {
		update_suggestion(name, sub.name, &best, &best_dist)
		for a in sub.aliases {
			update_suggestion(name, a, &best, &best_dist)
		}
	}
	return best
}


// match_destroy releases storage owned by a parse_command result.
match_destroy :: proc(m: ^Match_Result) {
	if m == nil {
		return
	}
	if m.owned && m.allocator.procedure != nil {
		for &slot in m.owned_slots {
			if slot.extra_strings != nil {
				delete(slot.extra_strings)
				slot.extra_strings = nil
			}
		}
		if m.owned_slots != nil {
			delete(m.owned_slots, m.allocator)
		}
		if m.owned_pos != nil {
			delete(m.owned_pos, m.allocator)
		}
		if m.owned_values != nil {
			delete(m.owned_values, m.allocator)
		}
	}
	m^ = {}
}

// match_string returns the raw string value for a flag name.
match_string :: proc(m: ^Match_Result, name: string) -> (string, bool) {
	slot := match_slot(m, name)
	if slot == nil || !slot_available(slot) {
		return "", false
	}
	return slot.raw, true
}

// match_int returns a parsed signed integer flag value.
match_int :: proc(m: ^Match_Result, name: string) -> (i64, bool) {
	slot := match_slot(m, name)
	if slot == nil || !slot_available(slot) || slot.kind != .Int {
		return 0, false
	}
	return slot.int_value, true
}

// match_uint returns a parsed unsigned integer flag value.
match_uint :: proc(m: ^Match_Result, name: string) -> (u64, bool) {
	slot := match_slot(m, name)
	if slot == nil || !slot_available(slot) || slot.kind != .Uint {
		return 0, false
	}
	return slot.uint_value, true
}

// match_float returns a parsed floating-point flag value.
match_float :: proc(m: ^Match_Result, name: string) -> (f64, bool) {
	slot := match_slot(m, name)
	if slot == nil || !slot_available(slot) || slot.kind != .Float {
		return 0, false
	}
	return slot.float_value, true
}

// match_bool returns a boolean flag value, or false when absent.
match_bool :: proc(m: ^Match_Result, name: string) -> bool {
	slot := match_slot(m, name)
	if slot == nil || !slot_available(slot) || slot.kind != .Bool {
		return false
	}
	return slot.bool_value
}

// match_count returns the occurrence count for a count flag.
match_count :: proc(m: ^Match_Result, name: string) -> int {
	slot := match_slot(m, name)
	if slot == nil || !slot_available(slot) || slot.kind != .Count {
		return 0
	}
	return slot.count
}

// match_strings returns collected values for a repeated string flag.
match_strings :: proc(m: ^Match_Result, name: string) -> []string {
	slot := match_slot(m, name)
	if slot == nil || !slot_available(slot) || slot.kind != .String {
		return nil
	}
	return slot.strings
}

// match_positional returns a positional value by declared name or its default.
match_positional :: proc(m: ^Match_Result, name: string) -> (string, bool) {
	if m == nil || m.command == nil {
		return "", false
	}
	index, p := find_positional_def(m.command, name)
	if p == nil {
		return "", false
	}
	if index < len(m.positionals) {
		return m.positionals[index], true
	}
	if len(p.default_value) > 0 {
		return p.default_value, true
	}
	return "", false
}

// match_positionals returns every parsed positional value for the active command.
match_positionals :: proc(m: ^Match_Result) -> []string {
	if m == nil {
		return nil
	}
	return m.positionals
}

// match_subcommand returns the name of the matched subcommand.
match_subcommand :: proc(m: ^Match_Result) -> (string, bool) {
	if m == nil || len(m.subcommand) == 0 {
		return "", false
	}
	return m.subcommand, true
}
