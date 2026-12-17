package detect

// Shared types and small text helpers for the pure-Odin media parsers:
// HLS playlists, DASH manifests, the generic detector/menu builder and
// the X/Twitter handler. Every allocating type has a matching *_destroy
// proc taking the allocator it was built with; T{} is a valid zero state
// for every type here (empty slices, empty strings, nil Maybes/unions).

import "base:runtime"
import "core:strconv"
import "core:strings"

Detect_Error :: enum {
	None,
	Bad_Url,
	Bad_Playlist,
	Bad_Mpd,
	Bad_Xml,
	No_Segments,
	No_Period,
	Too_Many_Segments,
	Bad_Template,
	Bad_Value,
	Overflow,
}

Error :: union #shared_nil {
	Detect_Error,
	runtime.Allocator_Error,
}

MAX_SEGMENTS :: 500_000

lower_byte :: proc "contextless" (c: byte) -> byte {
	if c >= 'A' && c <= 'Z' {
		return c + ('a' - 'A')
	}
	return c
}

eq_ignore_case :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower_byte(a[i]) != lower_byte(b[i]) {
			return false
		}
	}
	return true
}

has_prefix_ignore_case :: proc "contextless" (s, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	return eq_ignore_case(s[:len(prefix)], prefix)
}

has_suffix_ignore_case :: proc "contextless" (s, suffix: string) -> bool {
	if len(s) < len(suffix) {
		return false
	}
	return eq_ignore_case(s[len(s) - len(suffix):], suffix)
}

trim_space :: proc "contextless" (s: string) -> string {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '\t' || s[start] == '\n' || s[start] == '\r') {
		start += 1
	}
	for end > start && (s[end - 1] == ' ' || s[end - 1] == '\t' || s[end - 1] == '\n' || s[end - 1] == '\r') {
		end -= 1
	}
	return s[start:end]
}

clone_string :: proc(s: string, allocator := context.allocator) -> string {
	if len(s) == 0 {
		return ""
	}
	return strings.clone(s, allocator)
}

free_string :: proc(s: string, allocator := context.allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

lower_owned :: proc(s: string, allocator := context.allocator) -> string {
	if len(s) == 0 {
		return ""
	}
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		strings.write_byte(&b, lower_byte(s[i]))
	}
	return strings.to_string(b)
}

upper_owned :: proc(s: string, allocator := context.allocator) -> string {
	if len(s) == 0 {
		return ""
	}
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 'a' && c <= 'z' {
			c -= 'a' - 'A'
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

write_u64_to_builder :: proc(b: ^strings.Builder, value: u64) {
	digits: [20]byte
	n := 0
	v := value
	for {
		digits[n] = byte('0' + v % 10)
		n += 1
		v /= 10
		if v == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		strings.write_byte(b, digits[i])
	}
}

parse_u64_strict :: proc(s: string) -> (value: u64, ok: bool) {
	text := trim_space(s)
	if len(text) == 0 {
		return 0, false
	}
	return strconv.parse_u64(text, 10)
}

parse_i64_strict :: proc(s: string) -> (value: i64, ok: bool) {
	text := trim_space(s)
	if len(text) == 0 {
		return 0, false
	}
	return strconv.parse_i64(text, 10)
}

parse_u32_strict :: proc(s: string) -> (value: u32, ok: bool) {
	text := trim_space(s)
	if len(text) == 0 {
		return 0, false
	}
	v, vok := strconv.parse_u64(text, 10)
	if !vok || v > u64(max(u32)) {
		return 0, false
	}
	return u32(v), true
}

parse_f64_strict :: proc(s: string) -> (value: f64, ok: bool) {
	text := trim_space(s)
	if len(text) == 0 {
		return 0, false
	}
	return strconv.parse_f64(text)
}

leading_number :: proc(s: string) -> (value: f64, ok: bool) {
	text := trim_space(s)
	end := 0
	for end < len(text) {
		c := text[end]
		if (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '+' {
			end += 1
		} else {
			break
		}
	}
	if end == 0 {
		return 0, false
	}
	return strconv.parse_f64(text[:end])
}

saturating_add_u64 :: proc(a, b: u64) -> u64 {
	if a > max(u64) - b {
		return max(u64)
	}
	return a + b
}

saturating_sub_u64 :: proc(a, b: u64) -> u64 {
	if a < b {
		return 0
	}
	return a - b
}

checked_add_u64 :: proc(a, b: u64) -> (u64, bool) {
	if a > max(u64) - b {
		return 0, false
	}
	return a + b, true
}

checked_mul_u64 :: proc(a, b: u64) -> (u64, bool) {
	if a != 0 && b > max(u64) / a {
		return 0, false
	}
	return a * b, true
}

Name_Value :: struct {
	name:  string,
	value: string,
}

name_value_find :: proc(list: []Name_Value, name: string) -> Maybe(string) {
	for pair in list {
		if pair.name == name {
			return pair.value
		}
	}
	return nil
}

name_value_destroy_list :: proc(list: [dynamic]Name_Value, allocator := context.allocator) {
	for pair in list {
		free_string(pair.name, allocator)
		free_string(pair.value, allocator)
	}
	delete(list)
}

Key_Method :: enum {
	None,
	Aes128,
	Sample_Aes,
	Other,
}

Key :: struct {
	method:  Key_Method,
	uri:     string,
	has_uri: bool,
	iv:      [16]byte,
	has_iv:  bool,
	other:   string,
}

key_destroy :: proc(key: Key, allocator := context.allocator) {
	free_string(key.uri, allocator)
	free_string(key.other, allocator)
}

key_clone :: proc(key: Key, allocator := context.allocator) -> Key {
	out := key
	out.uri = clone_string(key.uri, allocator)
	out.other = clone_string(key.other, allocator)
	return out
}

iv_for :: proc(key: Key, sequence: u64) -> [16]byte {
	if key.has_iv {
		return key.iv
	}
	out: [16]byte
	v := sequence
	for i := 15; i >= 0; i -= 1 {
		out[i] = byte(v & 0xff)
		v >>= 8
		if v == 0 {
			break
		}
	}
	return out
}

Rendition_Kind :: enum {
	Unknown,
	Audio,
	Video,
	Subtitles,
	Closed_Captions,
}

Rendition :: struct {
	kind:       Rendition_Kind,
	group_id:   string,
	name:       string,
	language:   string,
	has_name:   bool,
	has_lang:   bool,
	is_default: bool,
	autoselect: bool,
	uri:        string,
	has_uri:    bool,
}

rendition_destroy :: proc(r: Rendition, allocator := context.allocator) {
	free_string(r.group_id, allocator)
	free_string(r.name, allocator)
	free_string(r.language, allocator)
	free_string(r.uri, allocator)
}

Variant :: struct {
	uri:               string,
	bandwidth:         Maybe(u64),
	average_bandwidth: Maybe(u64),
	width:             Maybe(u32),
	height:            Maybe(u32),
	codecs:            string,
	has_codecs:        bool,
	frame_rate:        Maybe(f64),
	audio_group:       string,
	has_audio_group:   bool,
}

variant_destroy :: proc(v: Variant, allocator := context.allocator) {
	free_string(v.uri, allocator)
	free_string(v.codecs, allocator)
	free_string(v.audio_group, allocator)
}

Byte_Range_Len_Off :: struct {
	length: u64,
	offset: u64,
}

Segment :: struct {
	uri:            string,
	duration:       f64,
	byte_range:     Maybe(Byte_Range_Len_Off),
	fallback_range: Maybe(Byte_Range_Len_Off),
	key:            Key,
	has_key:        bool,
	sequence:       u64,
	init:           bool,
}

segment_destroy :: proc(seg: Segment, allocator := context.allocator) {
	free_string(seg.uri, allocator)
	if seg.has_key {
		key_destroy(seg.key, allocator)
	}
}

Master_Playlist :: struct {
	variants:   [dynamic]Variant,
	renditions: [dynamic]Rendition,
}

master_destroy :: proc(m: Master_Playlist, allocator := context.allocator) {
	for v in m.variants {
		variant_destroy(v, allocator)
	}
	delete(m.variants)
	for r in m.renditions {
		rendition_destroy(r, allocator)
	}
	delete(m.renditions)
}

Media_Playlist :: struct {
	segments:        [dynamic]Segment,
	target_duration: f64,
	media_sequence:  u64,
	end_list:        bool,
	encrypted:       bool,
	container:       string,
}

media_destroy :: proc(m: Media_Playlist, allocator := context.allocator) {
	for seg in m.segments {
		segment_destroy(seg, allocator)
	}
	delete(m.segments)
	free_string(m.container, allocator)
}

media_duration :: proc(m: Media_Playlist) -> f64 {
	total := 0.0
	for seg in m.segments {
		total += seg.duration
	}
	return total
}

media_is_protected :: proc(m: Media_Playlist) -> bool {
	for seg in m.segments {
		if seg.has_key && seg.key.method != .Aes128 {
			return true
		}
	}
	return false
}

media_is_fmp4 :: proc(m: Media_Playlist) -> bool {
	for seg in m.segments {
		if seg.init && !has_suffix_ignore_case(url_path(seg.uri), ".ts") {
			return true
		}
	}
	return false
}

Playlist :: union {
	Master_Playlist,
	Media_Playlist,
}

playlist_destroy :: proc(p: Playlist, allocator := context.allocator) {
	switch v in p {
	case Master_Playlist:
		master_destroy(v, allocator)
	case Media_Playlist:
		media_destroy(v, allocator)
	case nil:
	}
}

Track_Kind :: enum {
	Other,
	Video,
	Audio,
	Text,
}

Inclusive_Range :: struct {
	first: u64,
	last:  u64,
}

Segment_Ref :: struct {
	url:      string,
	range:    Maybe(Byte_Range_Len_Off),
	duration: f64,
}

segment_ref_destroy :: proc(seg: Segment_Ref, allocator := context.allocator) {
	free_string(seg.url, allocator)
}

File_Addressing :: struct {
	url: string,
}

Indexed_Addressing :: struct {
	url:   string,
	init:  Maybe(Inclusive_Range),
	index: Inclusive_Range,
}

Segments_Addressing :: struct {
	init:     Segment_Ref,
	has_init: bool,
	media:    [dynamic]Segment_Ref,
}

Addressing :: union {
	File_Addressing,
	Indexed_Addressing,
	Segments_Addressing,
}

addressing_destroy :: proc(a: Addressing, allocator := context.allocator) {
	switch v in a {
	case File_Addressing:
		free_string(v.url, allocator)
	case Indexed_Addressing:
		free_string(v.url, allocator)
	case Segments_Addressing:
		if v.has_init {
			segment_ref_destroy(v.init, allocator)
		}
		for seg in v.media {
			segment_ref_destroy(seg, allocator)
		}
		delete(v.media)
	case nil:
	}
}

Representation :: struct {
	id:              string,
	kind:            Track_Kind,
	bandwidth:       u64,
	width:           Maybe(u32),
	height:          Maybe(u32),
	codecs:          string,
	has_codecs:      bool,
	mime_type:       string,
	has_mime:        bool,
	lang:            string,
	has_lang:        bool,
	frame_rate:      string,
	has_frame_rate:  bool,
	protected:       bool,
	base:            string,
	period_duration: Maybe(f64),
	addressing:      Addressing,
}

representation_destroy :: proc(r: Representation, allocator := context.allocator) {
	free_string(r.id, allocator)
	free_string(r.codecs, allocator)
	free_string(r.mime_type, allocator)
	free_string(r.lang, allocator)
	free_string(r.frame_rate, allocator)
	free_string(r.base, allocator)
	addressing_destroy(r.addressing, allocator)
}

Adaptation_Set :: struct {
	id:              string,
	has_id:          bool,
	kind:            Track_Kind,
	lang:            string,
	has_lang:        bool,
	representations: [dynamic]Representation,
}

adaptation_set_destroy :: proc(s: Adaptation_Set, allocator := context.allocator) {
	free_string(s.id, allocator)
	free_string(s.lang, allocator)
	for r in s.representations {
		representation_destroy(r, allocator)
	}
	delete(s.representations)
}

Period :: struct {
	id:       string,
	has_id:   bool,
	start:    f64,
	duration: Maybe(f64),
	sets:     [dynamic]Adaptation_Set,
}

period_destroy :: proc(p: Period, allocator := context.allocator) {
	free_string(p.id, allocator)
	for s in p.sets {
		adaptation_set_destroy(s, allocator)
	}
	delete(p.sets)
}

Mpd :: struct {
	is_dynamic: bool,
	duration:  Maybe(f64),
	title:     string,
	has_title: bool,
	periods:   [dynamic]Period,
}

mpd_destroy :: proc(m: Mpd, allocator := context.allocator) {
	free_string(m.title, allocator)
	for p in m.periods {
		period_destroy(p, allocator)
	}
	delete(m.periods)
}

mpd_total_duration :: proc(m: Mpd) -> f64 {
	if m.duration != nil {
		return m.duration.?
	}
	total := 0.0
	for p in m.periods {
		if p.duration != nil {
			total += p.duration.?
		}
	}
	return total
}

Dash_Choice :: struct {
	id:         string,
	url:        string,
	audio:      string,
	has_audio:  bool,
	audio_only: bool,
	height:     Maybe(u32),
	bandwidth:  u64,
	av1:        bool,
	protected:  bool,
	menu_ext:   string,
	duration:   f64,
}

dash_choice_destroy :: proc(c: Dash_Choice, allocator := context.allocator) {
	free_string(c.id, allocator)
	free_string(c.url, allocator)
	free_string(c.audio, allocator)
	free_string(c.menu_ext, allocator)
}

dash_choices_destroy :: proc(list: [dynamic]Dash_Choice, allocator := context.allocator) {
	for c in list {
		dash_choice_destroy(c, allocator)
	}
	delete(list)
}

Media_Kind :: enum {
	Video,
	Audio,
	Subtitles,
}

Stream_Info :: struct {
	width:     Maybe(u32),
	height:    Maybe(u32),
	duration:  Maybe(f64),
	estimated: bool,
}

Subtitle_Format :: enum {
	Hls_Vtt,
	File,
}

Subtitle_Track :: struct {
	language:   string,
	name:       string,
	has_name:   bool,
	is_default: bool,
	auto:       bool,
	url:        string,
	format:     Subtitle_Format,
	embed:      bool,
	save:       bool,
}

subtitle_track_destroy :: proc(s: Subtitle_Track, allocator := context.allocator) {
	free_string(s.language, allocator)
	free_string(s.name, allocator)
	free_string(s.url, allocator)
}

Direct_Source :: struct {
	url: string,
}

Hls_Source :: struct {
	playlist:  string,
	audio:     string,
	has_audio: bool,
}

Media_Source :: union {
	Direct_Source,
	Hls_Source,
}

media_source_destroy :: proc(src: Media_Source, allocator := context.allocator) {
	switch v in src {
	case Direct_Source:
		free_string(v.url, allocator)
	case Hls_Source:
		free_string(v.playlist, allocator)
		free_string(v.audio, allocator)
	case nil:
	}
}

Video_Option :: struct {
	label:     string,
	size:      Maybe(u64),
	ext:       string,
	source:    Media_Source,
	title:     string,
	has_title: bool,
	info:      Stream_Info,
}

Media_Item :: Video_Option

video_option_destroy :: proc(o: Video_Option, allocator := context.allocator) {
	free_string(o.label, allocator)
	free_string(o.ext, allocator)
	free_string(o.title, allocator)
	media_source_destroy(o.source, allocator)
}

Video_Menu :: struct {
	items:     [dynamic]Video_Option,
	kind:      Media_Kind,
	subtitles: [dynamic]Subtitle_Track,
}

video_menu_destroy :: proc(m: Video_Menu, allocator := context.allocator) {
	for o in m.items {
		video_option_destroy(o, allocator)
	}
	delete(m.items)
	for s in m.subtitles {
		subtitle_track_destroy(s, allocator)
	}
	delete(m.subtitles)
}
