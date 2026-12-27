package ono

import "core:strconv"
import "core:strings"

// Accept-Encoding negotiation for the compression middleware. It reads q values, `*`, and the
// server order of the configured encodings for ties.

@(private)
Compress_Accept :: struct {
	has_zstd:  bool,
	has_gzip:  bool,
	has_star:  bool,
	zstd_q:    f64,
	gzip_q:    f64,
	star_q:    f64,
}

// compress_pick_encoding chooses the best configured encoding for this Accept-Encoding value.
@(private)
compress_pick_encoding :: proc(d: ^Compress_Data, accept: string) -> (Encoding, bool) {
	if len(accept) == 0 {
		return .Zstd, false
	}
	parsed := compress_parse_accept(accept)
	best := Encoding.Zstd
	best_q := 0.0
	found := false
	for enc in d.encodings {
		q := 0.0
		ok := false
		switch enc {
		case .Zstd:
			switch {
			case parsed.has_zstd:
				q, ok = parsed.zstd_q, true
			case parsed.has_star:
				q, ok = parsed.star_q, true
			}
		case .Gzip:
			switch {
			case parsed.has_gzip:
				q, ok = parsed.gzip_q, true
			case parsed.has_star:
				q, ok = parsed.star_q, true
			}
		}
		if ok && q > 0 && (!found || q > best_q) {
			best = enc
			best_q = q
			found = true
		}
	}
	return best, found
}

// compress_parse_accept reads the entries of an Accept-Encoding value.
@(private)
compress_parse_accept :: proc(accept: string) -> (out: Compress_Accept) {
	i := 0
	for i <= len(accept) {
		j := i
		for j < len(accept) && accept[j] != ',' {
			j += 1
		}
		compress_parse_accept_entry(accept[i:j], &out)
		if j >= len(accept) {
			break
		}
		i = j + 1
	}
	return out
}

// compress_parse_accept_entry reads one entry, with its optional parameters.
@(private)
compress_parse_accept_entry :: proc(entry: string, out: ^Compress_Accept) {
	text := trim_ows(entry)
	if len(text) == 0 {
		return
	}
	name := text
	params := ""
	if semi := strings.index_byte(text, ';'); semi >= 0 {
		name = trim_ows(text[:semi])
		params = text[semi + 1:]
	}
	q, present, valid := compress_parse_q(params)
	if present && !valid {
		q = 0
	}
	if !present {
		q = 1
	}
	switch {
	case eq_ci_ascii(name, "zstd"):
		if !out.has_zstd || q > out.zstd_q {
			out.has_zstd, out.zstd_q = true, q
		}
	case eq_ci_ascii(name, "gzip"):
		if !out.has_gzip || q > out.gzip_q {
			out.has_gzip, out.gzip_q = true, q
		}
	case name == "*":
		if !out.has_star || q > out.star_q {
			out.has_star, out.star_q = true, q
		}
	}
}

// compress_parse_q finds a q parameter inside the parameters of one entry.
@(private)
compress_parse_q :: proc(params: string) -> (q: f64, present: bool, valid: bool) {
	q = 1
	valid = true
	if len(params) == 0 {
		return q, false, true
	}
	i := 0
	for i <= len(params) {
		j := i
		for j < len(params) && params[j] != ';' {
			j += 1
		}
		part := trim_ows(params[i:j])
		if len(part) >= 1 && (part[0] == 'q' || part[0] == 'Q') {
			tail := trim_ows(part[1:])
			if len(tail) > 0 && tail[0] == '=' {
				value_text := trim_ows(tail[1:])
				value, ok := strconv.parse_f64(value_text)
				present = true
				if !ok || value < 0 || value > 1 {
					valid = false
				} else {
					q = value
				}
			}
		}
		if j >= len(params) {
			break
		}
		i = j + 1
	}
	return q, present, valid
}
