// Portable rich text styles over a paragraph: a styled-span list
// selects size, weight, italic, color and family per span of the
// paragraph text, so one paragraph can mix sizes and weights.
//
// Spans are byte ranges into the text in logical order. They must
// be sorted, non-overlapping and in bounds; gaps between spans use
// the default style (engine pixel size, weight 400, upright, the
// fontconfig fallback chain). Style values are resolved at shaping
// time: size_px 0 means the engine size, weight 0 means 400, and
// an empty family means the fallback chain (with registered
// families taking priority when they cover a rune). Weight is the
// CSS-style 100-900 scale; 0 is accepted as "default" only.
//
// layout_into_styled is the portable core: it takes backend
// clusters plus per-cluster styles and per-cluster metrics and
// lays out with a per-line height of the maximum run height on
// the line. layout_paragraph_styled is the engine entry point
// (Linux shaping today, Unsupported stub elsewhere). The resolved
// style of each run is carried on Positioned_Run.style.
package text

import "onaz:gfx/canvas"

// Text_Style is the appearance of one styled span. The zero value
// is the default style. family names a registered font family
// (see register_font_file/register_font_memory on Linux) or a
// fontconfig family; weight is 100-900 (0 = 400); size_px is
// device pixels (0 = engine size); color 0 draws as black.
Text_Style :: struct {
	family:  string,
	size_px: i32,
	weight:  i16,
	italic:  bool,
	color:   canvas.Color,
}

// Styled_Span applies style to text[start:end] (UTF-8 byte
// offsets, end exclusive). Hard-break runes inside a span are
// allowed; the break cluster itself carries the span style but
// lays out at zero advance.
Styled_Span :: struct {
	start, end: int,
	style:      Text_Style,
}

// validate_style checks one style value: weight must be 0
// (default) or 100-900, size must not be negative, and family
// must stay within the fontconfig pattern syntax the backend
// builds (no colon, comma, quote or control characters).
@(private)
validate_style :: proc(s: Text_Style) -> Text_Error {
	if s.weight != 0 && (s.weight < 100 || s.weight > 900) {
		return .Bad_Style
	}
	if s.size_px < 0 {
		return .Bad_Style
	}
	for i := 0; i < len(s.family); i += 1 {
		b := s.family[i]
		if b == ':' || b == ',' || b == '"' || b < 0x20 || b == 0x7f {
			return .Bad_Style
		}
	}
	return nil
}

// validate_spans checks a span list against text byte length and
// each style. Spans must be non-empty, sorted, non-overlapping
// and inside [0, len(text)]. Gaps are allowed (default style).
@(private)
validate_spans :: proc(text: string, spans: []Styled_Span) -> Text_Error {
	prev_end := 0
	for sp in spans {
		if sp.start < prev_end || sp.end <= sp.start || sp.end > len(text) {
			return .Bad_Span
		}
		if err := validate_style(sp.style); err != nil {
			return err
		}
		prev_end = sp.end
	}
	return nil
}

// style_at_offset resolves the style for a byte offset: the span
// containing it, or the default (zero) style in a gap. Callers
// pass validated spans, so a linear scan is enough; offsets past
// the last span take the default style.
@(private)
style_at_offset :: proc(spans: []Styled_Span, offset: int) -> Text_Style {
	for sp in spans {
		if offset < sp.start {
			break
		}
		if offset < sp.end {
			return sp.style
		}
	}
	return {}
}

// resolved_style fills the defaults a backend shapes at: engine
// size for size_px 0 and weight 400 for weight 0. Family, italic
// and color pass through unchanged.
@(private)
resolved_style :: proc(s: Text_Style, engine_px: i32) -> Text_Style {
	out := s
	if out.size_px <= 0 {
		out.size_px = engine_px
	}
	if out.weight <= 0 {
		out.weight = 400
	}
	return out
}

// styles_equal compares every field; used to split runs at style
// changes in the styled core.
@(private)
styles_equal :: proc(a, b: Text_Style) -> bool {
	return a.family == b.family && a.size_px == b.size_px &&
		a.weight == b.weight && a.italic == b.italic && a.color == b.color
}

// layout_into_styled is layout_into with per-cluster styles and
// metrics. cluster_styles[i] and cluster_metrics[i] describe
// cluster i: runs split at style changes (in addition to script,
// level and font), every placed run carries its style, and each
// line's height is the maximum cluster line height on that line
// (its ascent likewise), with baselines accumulating line by
// line. Empty lines use metrics. Length mismatches are
// Bad_Advance (styles) / Bad_Options (metrics); invalid style
// values are Bad_Style. All other validation, counting and
// visual-order semantics match layout_into.
@(require_results)
layout_into_styled :: proc(
	text: string,
	clusters: []Cluster,
	advances: []i32,
	metrics: Paragraph_Metrics,
	cluster_styles: []Text_Style,
	cluster_metrics: []Paragraph_Metrics,
	opts: Paragraph_Opts,
	out_lines: []Line,
	out_runs: []Positioned_Run,
) -> (line_count, run_count: int, err: Text_Error) {
	return layout_into_ex(text, clusters, advances, metrics, cluster_styles, cluster_metrics, opts, out_lines, out_runs)
}

// layout_paragraph_styled shapes text through the compile-time
// backend applying spans (HarfBuzz on Linux, Unsupported stub
// elsewhere), then lays out with per-line heights from the
// per-run metrics. The result owns its layout plus copies of
// the clusters, advances and per-cluster styles; release it
// with delete_paragraph_layout. A nil or empty span list yields
// the default style everywhere (uniform line heights).
@(require_results)
layout_paragraph_styled :: proc(
	e: ^Engine,
	text: string,
	spans: []Styled_Span,
	opts: Paragraph_Opts,
	allocator := context.allocator,
) -> (out: Paragraph_Layout, err: Error) {
	if verr := validate_spans(text, spans); verr != nil {
		return {}, verr
	}
	clusters, advances, metrics, styles, cmetrics, serr := shape_paragraph_styled(e, text, spans, allocator)
	if serr != nil {
		return {}, serr
	}
	defer delete(clusters, allocator)
	defer delete(advances, allocator)
	defer delete(styles, allocator)
	defer delete(cmetrics, allocator)
	return finish_paragraph_layout(text, clusters, advances, metrics, styles, cmetrics, opts, allocator)
}
