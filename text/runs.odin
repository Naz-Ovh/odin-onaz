// Portable run construction over backend-resolved text clusters.
//
// A backend (HarfBuzz, DirectWrite, CoreText, ...) resolves a line into
// indivisible clusters tagged with script, bidi level and font. This
// package only groups consecutive clusters sharing all three tags into
// runs. It never shapes, detects scripts or levels, picks fonts, or
// reorders: runs stay in logical (input) order and the bidi level is
// carried through for a later visual-reordering step.
package text

import "core:unicode/utf8"

// build_runs reports failures in the package-shared Text_Error
// (declared in text_error.odin): Bad_Span, Invalid_Utf8 and
// Buffer_Too_Small from this file.

// Script_Id is a backend-assigned script identifier. This package only
// compares ids for equality; it never interprets them. Zero is the
// backend's unspecified/common value.
Script_Id :: distinct u32

// Font_Id is a backend-local font identifier, compared for equality only.
Font_Id :: distinct u32

// Cluster is one backend-resolved indivisible unit of text. start and
// end are UTF-8 byte offsets into the original text, end exclusive.
// Clusters arrive in logical order and tile the whole text exactly once
// (see README.md "Backend requirements").
Cluster :: struct {
	start, end: int,
	script:     Script_Id,
	bidi_level: u8,
	font:       Font_Id,
}

// Run is a maximal group of consecutive clusters sharing one
// (script, bidi_level, font) triple, in logical order. start/end are
// UTF-8 byte offsets of the first cluster's start and last cluster's
// end; first_cluster/cluster_count locate the group in the input.
Run :: struct {
	start, end:                    int,
	first_cluster, cluster_count:  int,
	script:                        Script_Id,
	bidi_level:                    u8,
	font:                          Font_Id,
}

// build_runs validates clusters against text and groups them into runs
// written to caller-owned out, in logical order. No allocation.
//
// On success count is the number of runs. If out is too small (a nil or
// short out is the counting idiom), count is the required number of
// runs, err is Buffer_Too_Small, and out is untouched. On Bad_Span or
// Invalid_Utf8 count is zero. Validation runs before the size check, so
// malformed input is reported even with a short out.
@(require_results)
build_runs :: proc(clusters: []Cluster, text: string, out: []Run) -> (count: int, err: Text_Error) {
	expected := 0
	prev_script: Script_Id
	prev_level: u8
	prev_font: Font_Id
	for c, i in clusters {
		if c.start != expected || c.end <= c.start || c.end > len(text) {
			return 0, .Bad_Span
		}
		if !utf8.valid_string(text[c.start:c.end]) {
			return 0, .Invalid_Utf8
		}
		if i == 0 || c.script != prev_script || c.bidi_level != prev_level || c.font != prev_font {
			count += 1
		}
		prev_script = c.script
		prev_level = c.bidi_level
		prev_font = c.font
		expected = c.end
	}
	if expected != len(text) {
		return 0, .Bad_Span
	}
	if count > len(out) {
		return count, .Buffer_Too_Small
	}
	run_i := 0
	for c, i in clusters {
		if i == 0 || c.script != clusters[i - 1].script || c.bidi_level != clusters[i - 1].bidi_level || c.font != clusters[i - 1].font {
			out[run_i] = Run {
				start = c.start,
				end = c.end,
				first_cluster = i,
				cluster_count = 1,
				script = c.script,
				bidi_level = c.bidi_level,
				font = c.font,
			}
			run_i += 1
		} else {
			out[run_i - 1].end = c.end
			out[run_i - 1].cluster_count += 1
		}
	}
	return count, nil
}
