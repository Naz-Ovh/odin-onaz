package ens

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import unicode_norm "onaz:text/unicode_norm"

// Full ENSIP-15 name normalization over the generated tables in
// ensip15_tables_generated.odin. The spec Unicode version is 17.0.0,
// the same as onaz:text/unicode_norm, so NFC/NFD steps reuse that
// package; the generator asserts the versions match.

// Error_Detail describes one ENSIP-15 normalization failure. The zero
// value is a successful result. cp_index is -1 when no single code
// point is responsible. For tokenization failures (Invalid_UTF8,
// Disallowed_Character from an input code point) cp_index counts code
// points in the input label; for later checks it counts code points
// in the normalized label. label_cp_offset counts code points from
// the start of the input name, including '.' separators.
Error_Detail :: struct {
	code:           Error,
	label_index:    int,
	label_cp_offset: int,
	cp_index:       int,
	cp:             rune,
}

@(private)
FE0F_CP :: rune(0xFE0F)

@(private)
Tok_Info :: struct {
	emoji:     bool,
	out_start: int,
	out_len:   int,
}

@(private)
Label_Work :: struct {
	allocator: runtime.Allocator,
	input:     [dynamic]rune,
	output:    [dynamic]rune,
	chars:     [dynamic]rune,
	toks:      [dynamic]Tok_Info,
	run:       [dynamic]rune,
}

// normalize returns the ENSIP-15-normalized form of name as an owned
// string (release with delete(result, allocator)). The empty name
// normalizes to "". Labels are split on '.', tokenized with emoji
// sequences matched longest-first, mapped, NFC-normalized and then
// checked per label (leading underscore, hyphen extension, combining
// marks, fenced characters, script groups, whole-script confusables
// and non-spacing marks).
@(require_results)
normalize :: proc(name: string, allocator := context.allocator) -> (string, Error) {
	normalized, detail := normalize_detailed(name, allocator)
	return normalized, detail.code
}

// beautify is normalize with the reference display tweaks: emoji are
// kept in canonical fully-qualified form (FE0F preserved) and U+03BE
// GREEK SMALL LETTER XI is replaced by U+039E GREEK CAPITAL LETTER XI
// in every label whose script group is not Greek.
@(require_results)
beautify :: proc(name: string, allocator := context.allocator) -> (string, Error) {
	beautified, detail := beautify_detailed(name, allocator)
	return beautified, detail.code
}

// normalize_detailed is normalize plus the failing label and code
// point position on error.
@(require_results)
normalize_detailed :: proc(name: string, allocator := context.allocator) -> (string, Error_Detail) {
	return normalize_mode(name, false, allocator)
}

// beautify_detailed is beautify plus failure detail.
@(require_results)
beautify_detailed :: proc(name: string, allocator := context.allocator) -> (string, Error_Detail) {
	return normalize_mode(name, true, allocator)
}

// normalize_label ENSIP-15-normalizes a single label (which must not
// contain '.'). The empty label normalizes to "".
@(require_results)
normalize_label :: proc(label: string, allocator := context.allocator) -> (string, Error) {
	normalized, detail := normalize_label_detailed(label, allocator)
	return normalized, detail.code
}

// normalize_label_detailed is normalize_label plus failure detail
// (label_index and label_cp_offset are always zero).
@(require_results)
normalize_label_detailed :: proc(label: string, allocator := context.allocator) -> (string, Error_Detail) {
	if len(label) == 0 {
		return "", Error_Detail{code = .None, cp_index = -1}
	}
	output, _, detail := process_label(label, false, allocator)
	if detail.code != .None {
		return "", detail
	}
	normalized, err := runes_to_string(output[:], allocator)
	delete(output, allocator)
	if err != .None {
		return "", Error_Detail{code = err, cp_index = -1}
	}
	return normalized, Error_Detail{code = .None, cp_index = -1}
}

@(private, require_results)
normalize_mode :: proc(name: string, beautify_mode: bool, allocator: runtime.Allocator) -> (string, Error_Detail) {
	if len(name) == 0 {
		return "", Error_Detail{code = .None, cp_index = -1}
	}
	builder, berr := strings.builder_make(allocator)
	if berr != nil {
		return "", Error_Detail{code = .Alloc_Failed, cp_index = -1}
	}
	label_index := 0
	cp_offset := 0
	start := 0
	for i in 0 ..= len(name) {
		if i != len(name) && name[i] != '.' {
			continue
		}
		output, input_len, detail := process_label(name[start:i], beautify_mode, allocator)
		if detail.code != .None {
			detail.label_index = label_index
			detail.label_cp_offset = cp_offset
			strings.builder_destroy(&builder)
			return "", detail
		}
		if label_index > 0 {
			if _, werr := strings.write_byte(&builder, '.'); werr != nil {
				delete(output, allocator)
				strings.builder_destroy(&builder)
				return "", Error_Detail{code = .Alloc_Failed, label_index = label_index, label_cp_offset = cp_offset, cp_index = -1}
			}
		}
		for cp in output {
			if _, werr := strings.write_rune(&builder, cp); werr != nil {
				delete(output, allocator)
				strings.builder_destroy(&builder)
				return "", Error_Detail{code = .Alloc_Failed, label_index = label_index, label_cp_offset = cp_offset, cp_index = -1}
			}
		}
		delete(output, allocator)
		cp_offset += input_len + 1
		label_index += 1
		start = i + 1
	}
	return strings.to_string(builder), Error_Detail{code = .None, cp_index = -1}
}

@(private, require_results)
runes_to_string :: proc(cps: []rune, allocator: runtime.Allocator) -> (string, Error) {
	if len(cps) == 0 {
		return "", .None
	}
	builder, berr := strings.builder_make(allocator)
	if berr != nil {
		return "", .Alloc_Failed
	}
	for cp in cps {
		if _, werr := strings.write_rune(&builder, cp); werr != nil {
			strings.builder_destroy(&builder)
			return "", .Alloc_Failed
		}
	}
	return strings.to_string(builder), .None
}

@(private, require_results)
decode_input_runes :: proc(w: ^Label_Work, label: string) -> Error_Detail {
	rest := label
	for len(rest) > 0 {
		r, width := utf8.decode_rune_in_string(rest)
		if width <= 0 || (r == utf8.RUNE_ERROR && width == 1) {
			return Error_Detail{code = .Invalid_UTF8, cp_index = len(w.input), cp = utf8.RUNE_ERROR}
		}
		rest = rest[width:]
		if _, aerr := append(&w.input, r); aerr != nil {
			return Error_Detail{code = .Alloc_Failed, cp_index = -1}
		}
	}
	return Error_Detail{code = .None, cp_index = -1}
}

@(private, require_results)
nfc_runes :: proc(cps: []rune, allocator: runtime.Allocator) -> ([]rune, Error) {
	return form_runes(cps, true, allocator)
}

@(private, require_results)
nfd_runes :: proc(cps: []rune, allocator: runtime.Allocator) -> ([]rune, Error) {
	return form_runes(cps, false, allocator)
}

@(private, require_results)
form_runes :: proc(cps: []rune, compose: bool, allocator: runtime.Allocator) -> ([]rune, Error) {
	if len(cps) == 0 {
		return nil, .None
	}
	text, err := runes_to_string(cps, allocator)
	if err != .None {
		return nil, err
	}
	normalized: string
	uerr: unicode_norm.Error
	if compose {
		normalized, uerr = unicode_norm.nfc(text, allocator)
	} else {
		normalized, uerr = unicode_norm.nfd(text, allocator)
	}
	delete(text, allocator)
	if uerr != .None {
		return nil, .Alloc_Failed
	}
	defer delete(normalized, allocator)
	out := make([dynamic]rune, 0, len(normalized), allocator)
	rest := normalized
	for len(rest) > 0 {
		r, width := utf8.decode_rune_in_string(rest)
		if width <= 0 || (r == utf8.RUNE_ERROR && width == 1) {
			delete(out)
			return nil, .Alloc_Failed
		}
		rest = rest[width:]
		if _, aerr := append(&out, r); aerr != nil {
			delete(out)
			return nil, .Alloc_Failed
		}
	}
	return out[:], .None
}

@(private, require_results)
flush_text_run :: proc(w: ^Label_Work) -> Error {
	if len(w.run) == 0 {
		return .None
	}
	nfc_out, err := nfc_runes(w.run[:], w.allocator)
	if err != .None {
		return err
	}
	defer delete(nfc_out, w.allocator)
	start := len(w.output)
	if _, aerr := append(&w.output, ..nfc_out); aerr != nil {
		return .Alloc_Failed
	}
	if _, aerr := append(&w.chars, ..nfc_out); aerr != nil {
		return .Alloc_Failed
	}
	if _, aerr := append(&w.toks, Tok_Info{emoji = false, out_start = start, out_len = len(nfc_out)}); aerr != nil {
		return .Alloc_Failed
	}
	clear(&w.run)
	return .None
}

@(private)
work_destroy :: proc(w: ^Label_Work) {
	delete(w.input)
	delete(w.chars)
	delete(w.toks)
	delete(w.run)
}

@(private, require_results)
work_init :: proc(w: ^Label_Work, label: string, allocator: runtime.Allocator) -> Error_Detail {
	w.allocator = allocator
	rune_dyns := [?]^[dynamic]rune{&w.input, &w.output, &w.chars, &w.run}
	for dyn in rune_dyns {
		created, aerr := make([dynamic]rune, 0, 16, allocator)
		if aerr != nil {
			return Error_Detail{code = .Alloc_Failed, cp_index = -1}
		}
		dyn^ = created
	}
	toks, aerr := make([dynamic]Tok_Info, 0, 4, allocator)
	if aerr != nil {
		return Error_Detail{code = .Alloc_Failed, cp_index = -1}
	}
	w.toks = toks
	return decode_input_runes(w, label)
}

@(private, require_results)
process_label :: proc(label: string, beautify_mode: bool, allocator: runtime.Allocator) -> (output: []rune, input_len: int, detail: Error_Detail) {
	w: Label_Work
	detail = work_init(&w, label, allocator)
	if detail.code != .None {
		work_destroy(&w)
		delete(w.output)
		return nil, 0, detail
	}
	input_len = len(w.input)
	i := 0
	for i < len(w.input) {
		if consumed, canonical, is_emoji := consume_emoji(w.input[i:]); is_emoji {
			if err := flush_text_run(&w); err != .None {
				detail = Error_Detail{code = err, cp_index = -1}
				work_destroy(&w)
				delete(w.output)
				return nil, input_len, detail
			}
			start := len(w.output)
			for cp in canonical {
				if !beautify_mode && cp == FE0F_CP {
					continue
				}
				if _, aerr := append(&w.output, cp); aerr != nil {
					detail = Error_Detail{code = .Alloc_Failed, cp_index = -1}
					work_destroy(&w)
					delete(w.output)
					return nil, input_len, detail
				}
			}
			if _, aerr := append(&w.toks, Tok_Info{emoji = true, out_start = start, out_len = len(w.output) - start}); aerr != nil {
				detail = Error_Detail{code = .Alloc_Failed, cp_index = -1}
				work_destroy(&w)
				delete(w.output)
				return nil, input_len, detail
			}
			i += consumed
			continue
		}
		cp := w.input[i]
		mapped, is_mapped := mapped_cps(cp)
		switch {
		case cp == '.':
			detail = Error_Detail{code = .Disallowed_Character, cp_index = i, cp = cp}
		case is_valid_cp(cp):
			if _, aerr := append(&w.run, cp); aerr != nil {
				detail = Error_Detail{code = .Alloc_Failed, cp_index = -1}
			}
		case is_mapped:
			if _, aerr := append(&w.run, ..mapped); aerr != nil {
				detail = Error_Detail{code = .Alloc_Failed, cp_index = -1}
			}
		case is_ignored_cp(cp):
		case:
			detail = Error_Detail{code = .Disallowed_Character, cp_index = i, cp = cp}
		}
		if detail.code != .None {
			work_destroy(&w)
			delete(w.output)
			return nil, input_len, detail
		}
		i += 1
	}
	if err := flush_text_run(&w); err != .None {
		work_destroy(&w)
		delete(w.output)
		return nil, input_len, Error_Detail{code = err, cp_index = -1}
	}
	if len(w.toks) == 0 {
		work_destroy(&w)
		delete(w.output)
		return nil, input_len, Error_Detail{code = .Empty_Label, cp_index = -1}
	}
	detail = check_label(&w, beautify_mode)
	if detail.code != .None {
		work_destroy(&w)
		delete(w.output)
		return nil, input_len, detail
	}
	result := w.output[:]
	w.output = nil
	work_destroy(&w)
	return result, input_len, Error_Detail{code = .None, cp_index = -1}
}

@(private, require_results)
check_label :: proc(w: ^Label_Work, beautify_mode: bool) -> Error_Detail {
	none_detail := Error_Detail{code = .None, cp_index = -1}
	// Leading-underscore rule: an underscore may only appear in the
	// leading run of underscores.
	last_underscore := -1
	for cp, idx in w.output {
		if cp == '_' {
			last_underscore = idx
		}
	}
	if last_underscore > 0 {
		for j := last_underscore - 1; j >= 0; j -= 1 {
			if w.output[j] != '_' {
				return Error_Detail{code = .Invalid_Underscore_Position, cp_index = last_underscore, cp = '_'}
			}
		}
	}
	emoji_path := len(w.toks) > 1 || w.toks[0].emoji
	all_ascii := true
	for cp in w.output {
		if cp >= 0x80 {
			all_ascii = false
			break
		}
	}
	group_idx := -1
	if !emoji_path && all_ascii {
		if len(w.output) >= 4 && w.output[2] == '-' && w.output[3] == '-' {
			return Error_Detail{code = .Invalid_Hyphen_Position, cp_index = 2, cp = '-'}
		}
	} else if len(w.chars) > 0 {
		if is_combining_mark(w.output[0]) {
			return Error_Detail{code = .Leading_Combining_Mark, cp_index = 0, cp = w.output[0]}
		}
		for tok_idx in 1 ..< len(w.toks) {
			tok := w.toks[tok_idx]
			if !tok.emoji && tok.out_len > 0 && is_combining_mark(w.output[tok.out_start]) {
				return Error_Detail{code = .Combining_Mark_After_Emoji, cp_index = tok.out_start, cp = w.output[tok.out_start]}
			}
		}
		if fenced_detail := check_fenced(w.output[:]); fenced_detail.code != .None {
			return fenced_detail
		}
		determined, detail := determine_group(w.chars[:], w.output[:], w.allocator)
		if detail.code != .None {
			return detail
		}
		group_idx = determined
		if group_detail := check_group(group_idx, w.chars[:], w.output[:], w.allocator); group_detail.code != .None {
			return group_detail
		}
		if whole_detail := check_whole(w.chars[:], w.output[:], w.allocator); whole_detail.code != .None {
			return whole_detail
		}
	}
	if beautify_mode {
		is_greek := group_idx >= 0 && ENSIP15_GROUP_NAME[group_idx] == "Greek"
		if !is_greek {
			for idx in 0 ..< len(w.output) {
				if w.output[idx] == 0x3BE {
					w.output[idx] = 0x39E
				}
			}
		}
	}
	return none_detail
}
