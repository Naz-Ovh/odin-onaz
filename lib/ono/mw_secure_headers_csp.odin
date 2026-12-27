package ono

import "core:mem"
import "core:strings"

// CSP_NONCE in a CSP source list is replaced by a fresh nonce for each request.
CSP_NONCE :: "'nonce'"

// CSP_NONCE_MARK stands for a nonce in a prepared CSP text. No checked source can contain it.
@(private)
CSP_NONCE_MARK :: "\x01"

// Csp is one Content-Security-Policy: every directive of CSP level 3. An empty field is left out.
// A source list holds hosts, schemes and quoted keywords; CSP_NONCE stands for the request nonce.
Csp :: struct {
	default_src:               []string,
	script_src:                []string,
	script_src_attr:           []string,
	script_src_elem:           []string,
	style_src:                 []string,
	style_src_attr:            []string,
	style_src_elem:            []string,
	img_src:                   []string,
	font_src:                  []string,
	connect_src:               []string,
	media_src:                 []string,
	object_src:                []string,
	frame_src:                 []string,
	child_src:                 []string,
	manifest_src:              []string,
	worker_src:                []string,
	base_uri:                  []string,
	form_action:               []string,
	frame_ancestors:           []string,
	navigate_to:               []string,
	sandbox:                   []string,
	require_trusted_types_for: []string,
	trusted_types:             []string,
	report_uri:                string,
	report_to:                 string,
	upgrade_insecure_requests: bool,
	block_all_mixed_content:   bool,
}

// Csp_Template is a CSP header whose sources hold one or more nonce markers. The literal pieces
// were checked and built once; a request only joins them with its nonce phrase.
@(private)
Csp_Template :: struct {
	name:          string,
	pieces:        []string,
	literal_bytes: int,
	nonce_count:   int,
}

// Csp_Writer counts a CSP text with buf nil, or writes it into buf when buf is set.
@(private)
Csp_Writer :: struct {
	buf:    []u8,
	off:    int,
	nonces: int,
}

@(private)
CSP_BARE_KEYWORDS :: [?]string{
	"self",
	"none",
	"unsafe-inline",
	"unsafe-eval",
	"strict-dynamic",
	"unsafe-hashes",
	"report-sample",
	"wasm-unsafe-eval",
	"inline-speculation-rules",
	"nonce",
	"sha256",
	"sha384",
	"sha512",
}

// csp_put copies data into the writer buffer when one is set, and counts its bytes.
@(private)
csp_put :: proc(w: ^Csp_Writer, data: string) {
	if w.buf != nil && len(data) > 0 {
		copy(w.buf[w.off:], data)
	}
	w.off += len(data)
}

// csp_directive_name starts a directive, with "; " after an earlier one.
@(private)
csp_directive_name :: proc(w: ^Csp_Writer, name: string) {
	if w.off > 0 {
		csp_put(w, "; ")
	}
	csp_put(w, name)
}

// csp_is_empty tells if the policy has no directive at all.
@(private)
csp_is_empty :: proc(csp: Csp) -> bool {
	return len(csp.default_src) == 0 && len(csp.script_src) == 0 && len(csp.script_src_attr) == 0 &&
		len(csp.script_src_elem) == 0 && len(csp.style_src) == 0 && len(csp.style_src_attr) == 0 &&
		len(csp.style_src_elem) == 0 && len(csp.img_src) == 0 && len(csp.font_src) == 0 &&
		len(csp.connect_src) == 0 && len(csp.media_src) == 0 && len(csp.object_src) == 0 &&
		len(csp.frame_src) == 0 && len(csp.child_src) == 0 && len(csp.manifest_src) == 0 &&
		len(csp.worker_src) == 0 && len(csp.base_uri) == 0 && len(csp.form_action) == 0 &&
		len(csp.frame_ancestors) == 0 && len(csp.navigate_to) == 0 && csp.sandbox == nil &&
		len(csp.require_trusted_types_for) == 0 && len(csp.trusted_types) == 0 &&
		len(csp.report_uri) == 0 && len(csp.report_to) == 0 &&
		!csp.upgrade_insecure_requests && !csp.block_all_mixed_content
}

// csp_source_problem checks one source of a source list.
@(private)
csp_source_problem :: proc(src: string) -> string {
	if len(src) == 0 {
		return "a CSP source is empty"
	}
	for ch in transmute([]u8)src {
		if ch <= ' ' || ch == ';' || ch == ',' || ch == 0x7f {
			return "a CSP source has a line break, `;`, `,` or a space"
		}
	}
	if src[0] == '\'' {
		if len(src) < 3 || src[len(src) - 1] != '\'' ||
		   strings.index_byte(src[1:len(src) - 1], '\'') >= 0 {
			return "a CSP keyword needs its opening and closing quote"
		}
		return ""
	}
	for keyword in CSP_BARE_KEYWORDS {
		if eq_ci_ascii(src, keyword) {
			return "a CSP keyword needs its quotes, such as 'self'"
		}
	}
	if strings.index_byte(src, '\'') >= 0 {
		return "a CSP source has a stray quote"
	}
	return ""
}

// csp_plain_problem checks a CSP value that is not a source list, such as report-uri.
@(private)
csp_plain_problem :: proc(text: string) -> string {
	if len(text) == 0 {
		return "a CSP value is empty"
	}
	for ch in transmute([]u8)text {
		if ch <= ' ' || ch == ';' || ch == ',' || ch == 0x7f {
			return "a CSP value has a line break, `;`, `,` or a space"
		}
	}
	return ""
}

// csp_add_sources writes one directive whose value is a source list.
@(private)
csp_add_sources :: proc(w: ^Csp_Writer, name: string, sources: []string) -> string {
	if len(sources) == 0 {
		return ""
	}
	for src in sources {
		if problem := csp_source_problem(src); len(problem) > 0 {
			return problem
		}
	}
	csp_directive_name(w, name)
	for src in sources {
		csp_put(w, " ")
		if src == CSP_NONCE {
			csp_put(w, CSP_NONCE_MARK)
			w.nonces += 1
		} else {
			csp_put(w, src)
		}
	}
	return ""
}

// csp_write writes or counts every directive of csp in a fixed order.
@(private)
csp_write :: proc(w: ^Csp_Writer, csp: Csp) -> string {
	lists := [?]struct{name: string, sources: []string}{
		{"default-src", csp.default_src},
		{"script-src", csp.script_src},
		{"script-src-attr", csp.script_src_attr},
		{"script-src-elem", csp.script_src_elem},
		{"style-src", csp.style_src},
		{"style-src-attr", csp.style_src_attr},
		{"style-src-elem", csp.style_src_elem},
		{"img-src", csp.img_src},
		{"font-src", csp.font_src},
		{"connect-src", csp.connect_src},
		{"media-src", csp.media_src},
		{"object-src", csp.object_src},
		{"frame-src", csp.frame_src},
		{"child-src", csp.child_src},
		{"manifest-src", csp.manifest_src},
		{"worker-src", csp.worker_src},
		{"base-uri", csp.base_uri},
		{"form-action", csp.form_action},
		{"frame-ancestors", csp.frame_ancestors},
		{"navigate-to", csp.navigate_to},
		{"require-trusted-types-for", csp.require_trusted_types_for},
		{"trusted-types", csp.trusted_types},
	}
	for item in lists {
		if problem := csp_add_sources(w, item.name, item.sources); len(problem) > 0 {
			return problem
		}
	}
	if csp.sandbox != nil {
		for tok in csp.sandbox {
			if problem := csp_plain_problem(tok); len(problem) > 0 {
				return problem
			}
		}
		csp_directive_name(w, "sandbox")
		for tok in csp.sandbox {
			csp_put(w, " ")
			csp_put(w, tok)
		}
	}
	if len(csp.report_uri) > 0 {
		if problem := csp_plain_problem(csp.report_uri); len(problem) > 0 {
			return problem
		}
		csp_directive_name(w, "report-uri")
		csp_put(w, " ")
		csp_put(w, csp.report_uri)
	}
	if len(csp.report_to) > 0 {
		for ch in transmute([]u8)csp.report_to {
			if !header_token_char(ch) {
				return "a CSP report-to name is not a token"
			}
		}
		csp_directive_name(w, "report-to")
		csp_put(w, " ")
		csp_put(w, csp.report_to)
	}
	if csp.upgrade_insecure_requests {
		csp_directive_name(w, "upgrade-insecure-requests")
	}
	if csp.block_all_mixed_content {
		csp_directive_name(w, "block-all-mixed-content")
	}
	return ""
}

// csp_text_build checks csp and builds its header text, with a marker byte at each nonce.
@(private)
csp_text_build :: proc(csp: Csp, allocator: mem.Allocator) -> (value: string, problem: string) {
	w1: Csp_Writer
	if p := csp_write(&w1, csp); len(p) > 0 {
		return "", p
	}
	buf, err := make([]u8, w1.off, allocator)
	if err != nil {
		return "", "out of memory"
	}
	w2 := Csp_Writer{buf = buf}
	if p := csp_write(&w2, csp); len(p) > 0 {
		return "", p
	}
	return string(buf[:w2.off]), ""
}

// csp_template_make splits prepared CSP text at its nonce markers into pieces.
@(private)
csp_template_make :: proc(value, name: string, allocator: mem.Allocator) -> (tpl: Csp_Template, problem: string) {
	nonces := strings.count(value, CSP_NONCE_MARK)
	pieces, err := make([]string, nonces + 1, allocator)
	if err != nil {
		return {}, "out of memory"
	}
	start := 0
	index := 0
	for i in 0 ..< len(value) {
		if value[i] == CSP_NONCE_MARK[0] {
			pieces[index] = value[start:i]
			index += 1
			start = i + 1
		}
	}
	pieces[index] = value[start:]
	return Csp_Template{
		name = name,
		pieces = pieces,
		literal_bytes = len(value) - nonces,
		nonce_count = nonces,
	}, ""
}
