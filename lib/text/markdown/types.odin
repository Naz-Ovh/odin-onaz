// Pure-Odin CommonMark + GFM pull parser and renderers.
// Zero-copy slices into the input document, flat event stream, WASM-safe.
package markdown

import "core:mem"

// Error is the public failure mode shared by parser and renderers.
Error :: enum u8 {
	None,
	Limit_Exceeded,
	Out_Of_Memory,
}

// Align is the column alignment of a GFM table cell.
Align :: enum u8 {
	None,
	Left,
	Center,
	Right,
}

// Options toggles GFM extensions, raw HTML and nesting depth.
Options :: struct {
	gfm_tables:        bool,
	gfm_strikethrough: bool,
	gfm_task_lists:    bool,
	gfm_autolinks:     bool,
	allow_raw_html:    bool,
	max_nesting:       int,
}

DEFAULT_OPTIONS :: Options{
	gfm_tables        = true,
	gfm_strikethrough = true,
	gfm_task_lists    = true,
	gfm_autolinks     = true,
	allow_raw_html    = false,
	max_nesting       = 64,
}

// Tag_Kind names container and inline elements in the flat event stream.
Tag_Kind :: enum u8 {
	Document,
	Paragraph,
	Heading,
	Block_Quote,
	Code_Block,
	List,
	List_Item,
	Table,
	Table_Head,
	Table_Row,
	Table_Cell,
	Emphasis,
	Strong,
	Strikethrough,
	Link,
	Image,
}

// Event_Kind names leaf events and start/end markers.
Event_Kind :: enum u8 {
	Start,
	End,
	Text,
	Code,
	Html,
	Soft_Break,
	Hard_Break,
	Rule,
	Task_Marker,
}

// Event is one flat pull-parser event; text/url/title borrow src when unescaped.
Event :: struct {
	kind:      Event_Kind,
	tag:       Tag_Kind,
	text:      string,
	url:       string,
	title:     string,
	level:     u8,
	ordered:   bool,
	start_num: u32,
	checked:   bool,
	align:     Align,
}

// Inline_Pending marks a placeholder draft event expanded after block parsing.
Inline_Pending :: struct {
	event_index: int,
	piece_start: int,
	piece_count: int,
}

// Reference stores one normalized link reference definition.
Reference :: struct {
	label: string,
	url:   string,
	title: string,
}

// Parse_Ctx owns all transient parser state and decoded string views.
Parse_Ctx :: struct {
	src:       string,
	opts:      Options,
	allocator: mem.Allocator,
	draft:     [dynamic]Event,
	events:    [dynamic]Event,
	pieces:    [dynamic]string,
	pending:   [dynamic]Inline_Pending,
	refs:       [dynamic]Reference,
	owned:      [dynamic]string,
	ws_toks:    [dynamic]Inline_Tok,
	ws_delims:  [dynamic]Inline_Delim,
	ws_brackets:[dynamic]Inline_Bracket,
	ws_matches: [dynamic]Inline_Match,
	err:        Error,
}

// Event_Owner sits immediately before the returned events slice in one block.
Event_Owner :: struct {
	total_size: int,
	owned:      [dynamic]string,
}

OWNER_OFFSET :: (size_of(Event_Owner) + align_of(Event) - 1) / align_of(Event) * align_of(Event)

// init_ctx sets explicit allocators and zero defaults.
@(private)
init_ctx :: proc(ctx: ^Parse_Ctx, src: string, opts: Options, allocator: mem.Allocator) {
	ctx.src = src
	ctx.opts = opts
	ctx.allocator = allocator
	ctx.draft.allocator = allocator
	ctx.events.allocator = allocator
	ctx.pieces.allocator = allocator
	ctx.pending.allocator = allocator
	ctx.refs.allocator = allocator
	ctx.owned.allocator = allocator
	ctx.ws_toks.allocator = allocator
	ctx.ws_delims.allocator = allocator
	ctx.ws_brackets.allocator = allocator
	ctx.ws_matches.allocator = allocator
}

// free_owned_strings releases decoded strings owned by the parse.
@(private)
free_owned_strings :: proc(ctx: ^Parse_Ctx) {
	for s in ctx.owned {
		if len(s) > 0 {
			delete(s, ctx.allocator)
		}
	}
	delete(ctx.owned)
	ctx.owned = {}
}

// free_refs releases normalized reference labels.
@(private)
free_refs :: proc(ctx: ^Parse_Ctx) {
	for ref in ctx.refs {
		if len(ref.label) > 0 {
			delete(ref.label, ctx.allocator)
		}
	}
	delete(ctx.refs)
	ctx.refs = {}
}

// release_scratch frees block-pass scratch arrays before final event allocation.
@(private)
release_scratch :: proc(ctx: ^Parse_Ctx) {
	delete(ctx.draft)
	delete(ctx.pieces)
	delete(ctx.pending)
	delete(ctx.ws_toks)
	delete(ctx.ws_delims)
	delete(ctx.ws_brackets)
	delete(ctx.ws_matches)
	ctx.draft = {}
	ctx.pieces = {}
	ctx.pending = {}
	ctx.ws_toks = {}
	ctx.ws_delims = {}
	ctx.ws_brackets = {}
	ctx.ws_matches = {}
}

// cleanup_ctx releases transient arrays; owned events are transferred out.
@(private)
cleanup_ctx :: proc(ctx: ^Parse_Ctx) {
	free_owned_strings(ctx)
	free_refs(ctx)
	delete(ctx.draft)
	delete(ctx.events)
	delete(ctx.pieces)
	delete(ctx.pending)
	delete(ctx.ws_toks)
	delete(ctx.ws_delims)
	delete(ctx.ws_brackets)
	delete(ctx.ws_matches)
	ctx.draft = {}
	ctx.events = {}
	ctx.pieces = {}
	ctx.pending = {}
	ctx.ws_toks = {}
	ctx.ws_delims = {}
	ctx.ws_brackets = {}
	ctx.ws_matches = {}
}

// own_clone allocates a copy of s and tracks it for events_destroy.
@(private, require_results)
own_clone :: proc(ctx: ^Parse_Ctx, s: string) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	b, aerr := mem.alloc_bytes_non_zeroed(len(s), 1, ctx.allocator)
	if aerr != nil || len(b) != len(s) {
		return "", false
	}
	copy(b, transmute([]u8)s)
	res := string(b)
	if _, err := non_zero_append(&ctx.owned, res); err != nil {
		delete(res, ctx.allocator)
		return "", false
	}
	return res, true
}

// own_buffer finishes a temporary byte buffer and keeps it alive in ctx.owned.
@(private, require_results)
own_buffer :: proc(ctx: ^Parse_Ctx, buf: ^[dynamic]u8) -> (string, bool) {
	if len(buf^) == 0 {
		delete(buf^)
		buf^ = {}
		return "", true
	}
	res := string(buf^[:])
	buf^ = {}
	if _, err := non_zero_append(&ctx.owned, res); err != nil {
		delete(res, ctx.allocator)
		return "", false
	}
	return res, true
}

// fail records an error once and reports whether parsing may continue.
@(private)
ctx_fail :: proc(ctx: ^Parse_Ctx, err: Error) -> bool {
	if ctx.err == .None {
		ctx.err = err
	}
	return false
}

// emit_event appends a draft event, propagating OOM.
@(private, require_results)
emit_event :: proc(ctx: ^Parse_Ctx, ev: Event) -> bool {
	if _, err := non_zero_append(&ctx.draft, ev); err != nil {
		return ctx_fail(ctx, .Out_Of_Memory)
	}
	return true
}

// append_pending records pieces for an inline block and appends its placeholder.
@(private, require_results)
append_pending :: proc(ctx: ^Parse_Ctx, lines: []string, start, end: int, trim_left: bool) -> bool {
	piece_start := len(ctx.pieces)
	for k in start ..< end {
		line := lines[k]
		if trim_left {
			line = trim_leading_space(line)
		}
		if _, err := non_zero_append(&ctx.pieces, line); err != nil {
			return ctx_fail(ctx, .Out_Of_Memory)
		}
	}
	idx := len(ctx.draft)
	if !emit_event(ctx, Event{kind = .Text}) {
		return false
	}
	if _, err := non_zero_append(&ctx.pending, Inline_Pending{
		event_index = idx,
		piece_start = piece_start,
		piece_count = end - start,
	}); err != nil {
		return ctx_fail(ctx, .Out_Of_Memory)
	}
	return true
}

// trim_leading_space strips ASCII spaces and tabs from the front of s.
@(private, require_results)
trim_leading_space :: proc(s: string) -> string {
	i := 0
	for i < len(s) && (s[i] == ' ' || s[i] == '\t') {
		i += 1
	}
	return s[i:]
}

// trim_trailing_space strips ASCII spaces and tabs from the end of s.
@(private, require_results)
trim_trailing_space :: proc(s: string) -> string {
	i := len(s)
	for i > 0 && (s[i - 1] == ' ' || s[i - 1] == '\t') {
		i -= 1
	}
	return s[:i]
}

// is_blank_line reports whether a line contains only spaces and tabs.
@(private, require_results)
is_blank_line :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] != ' ' && s[i] != '\t' {
			return false
		}
	}
	return true
}

// parse_events parses CommonMark + GFM into a flat zero-copy event slice.
@(require_results)
parse_events :: proc(
	src: string,
	opts := DEFAULT_OPTIONS,
	allocator := context.allocator,
) -> ([]Event, Error) {
	ctx := new(Parse_Ctx, allocator)
	if ctx == nil {
		return nil, .Out_Of_Memory
	}
	defer free(ctx, allocator)
	init_ctx(ctx, src, opts, allocator)
	defer cleanup_ctx(ctx)

	lines := split_lines(ctx, src)
	if ctx.err != .None {
		delete(lines)
		return nil, ctx.err
	}
	if rerr := non_zero_reserve(&ctx.draft, len(lines) * 3 + 16); rerr != nil {
		delete(lines)
		cleanup_ctx(ctx)
		return nil, .Out_Of_Memory
	}
	ok := parse_blocks(ctx, lines[:], 0, false, -1)
	delete(lines)
	if !ok || ctx.err != .None {
		cleanup_ctx(ctx)
		return nil, ctx.err if ctx.err != .None else .Out_Of_Memory
	}
	if !expand_pending(ctx) || ctx.err != .None {
		cleanup_ctx(ctx)
		return nil, ctx.err if ctx.err != .None else .Out_Of_Memory
	}
	release_scratch(ctx)
	events, err := finalize_events(ctx)
	if err != .None {
		cleanup_ctx(ctx)
		return nil, err
	}
	return events, .None
}

// expand_pending turns every pending inline placeholder into inline events.
@(private, require_results)
expand_pending :: proc(ctx: ^Parse_Ctx) -> bool {
	reserve_n := len(ctx.draft) + 16
	if len(ctx.pending) <= (max(int) - reserve_n) / 6 {
		reserve_n += len(ctx.pending) * 6
	}
	if rerr := non_zero_reserve(&ctx.events, reserve_n); rerr != nil {
		return ctx_fail(ctx, .Out_Of_Memory)
	}
	if len(ctx.pending) == 0 {
		for ev in ctx.draft {
			if _, err := non_zero_append(&ctx.events, ev); err != nil {
				return ctx_fail(ctx, .Out_Of_Memory)
			}
		}
		return true
	}
	pi := 0
	for idx in 0 ..< len(ctx.draft) {
		if pi < len(ctx.pending) && ctx.pending[pi].event_index == idx {
			pend := ctx.pending[pi]
			pi += 1
			s, ok := build_inline_source(ctx, pend)
			if !ok {
				return false
			}
			if !parse_inline(ctx, s) {
				return false
			}
		} else if _, err := non_zero_append(&ctx.events, ctx.draft[idx]); err != nil {
			return ctx_fail(ctx, .Out_Of_Memory)
		}
	}
	return true
}

// finalize_events moves events and owned strings into one owned block.
@(private, require_results)
finalize_events :: proc(ctx: ^Parse_Ctx) -> ([]Event, Error) {
	n := len(ctx.events)
	if n == 0 {
		free_owned_strings(ctx)
		return nil, .None
	}
	total, ovf := intrinsics_checked_total(n)
	if ovf {
		return nil, .Out_Of_Memory
	}
	buf, aerr := mem.alloc_bytes_non_zeroed(total, align_of(Event_Owner), ctx.allocator)
	if aerr != nil || len(buf) != total {
		return nil, .Out_Of_Memory
	}
	owner := (^Event_Owner)(raw_data(buf))
	owner.total_size = total
	owner.owned = ctx.owned
	ctx.owned = {}

	base := uintptr(raw_data(buf))
	events := ([^]Event)((^Event)(base + uintptr(OWNER_OFFSET)))[:n]
	copy(events, ctx.events[:])
	return events, .None
}

// intrinsics_checked_total computes header plus event payload size safely.
@(private, require_results)
intrinsics_checked_total :: proc(n: int) -> (int, bool) {
	payload, ovf := __builtin_overflow_mul(n, size_of(Event))
	if ovf {
		return 0, true
	}
	total, ovf2 := __builtin_overflow_add(payload, OWNER_OFFSET)
	if ovf2 {
		return 0, true
	}
	return total, false
}

// __builtin_overflow_mul/add wrappers avoid importing base:intrinsics here.
@(private, require_results)
__builtin_overflow_mul :: #force_inline proc "contextless" (a, b: int) -> (int, bool) {
	if a == 0 || b == 0 {
		return 0, false
	}
	if a > max(int) / b {
		return 0, true
	}
	return a * b, false
}

@(private, require_results)
__builtin_overflow_add :: #force_inline proc "contextless" (a, b: int) -> (int, bool) {
	if a > max(int) - b {
		return 0, true
	}
	return a + b, false
}

// events_destroy releases the event block and all decoded strings it owns.
events_destroy :: proc(events: []Event, allocator := context.allocator) {
	if len(events) == 0 {
		return
	}
	base := uintptr(raw_data(events)) - uintptr(OWNER_OFFSET)
	owner := (^Event_Owner)(base)
	for s in owner.owned {
		if len(s) > 0 {
			delete(s, allocator)
		}
	}
	delete(owner.owned)
	total := owner.total_size
	owner^ = {}
	bytes := ([^]u8)((^u8)(base))[:total]
	mem.free_bytes(bytes, allocator)
}
