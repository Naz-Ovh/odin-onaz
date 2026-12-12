package bencode

// Tracker tiers, web seeds and free-text fields cleaned from torrent
// roots (BEP 3/19/47 shapes), shared by parse_torrent and
// parse_info_bytes.

import "core:mem"
import "core:strings"

// ---- trackers and web seeds ----

TRACKER_SCHEMES := []string{"http://", "https://", "udp://"}
WEB_SCHEMES := []string{"http://", "https://"}

has_any_scheme :: proc(url: string, schemes: []string) -> bool {
	for s in schemes {
		if has_prefix_ignore_case(url, s) {
			return true
		}
	}
	return false
}

// append_clean_url validates one trimmed url and appends a clone to
// tier and seen (seen holds borrowed headers of the same strings for
// dedup; it is never freed string-wise). Returns (added, ok).
append_clean_url :: proc(tier: ^[dynamic]string, seen: ^[dynamic]string, url: string, schemes: []string, allocator: mem.Allocator) -> (bool, bool) {
	if url == "" || !has_any_scheme(url, schemes) {
		return false, true
	}
	if len(seen^) >= MAX_URLS {
		return false, true
	}
	for prev in seen^ {
		if prev == url {
			return false, true
		}
	}
	cloned, cerr := strings.clone(url, allocator)
	if cerr != nil {
		return false, false
	}
	_, aerr := append(tier, cloned)
	if aerr != nil {
		if len(cloned) > 0 {
			delete(cloned, allocator)
		}
		return false, false
	}
	_, serr := append(seen, cloned)
	if serr != nil {
		return false, false
	}
	return true, true
}

destroy_partial_tiers :: proc(tiers: [dynamic][]string, tier: [dynamic]string, seen: [dynamic]string, allocator: mem.Allocator) {
	destroy_dyn_strings(tier, allocator)
	for t in tiers {
		for url in t {
			if len(url) > 0 {
				delete(url, allocator)
			}
		}
		if len(t) > 0 {
			delete(t, allocator)
		}
	}
	delete(tiers)
	delete(seen)
}

root_trackers :: proc(root: ^Dict, allocator: mem.Allocator) -> ([][]string, bool) {
	tiers := make([dynamic][]string, allocator)
	seen := make([dynamic]string, allocator)
	if announce_list, ok := dict_get_list(root, "announce-list"); ok {
		for tier_val in announce_list.items {
			tier_list, tok := value_as_list(tier_val)
			if !tok {
				continue
			}
			tier := make([dynamic]string, allocator)
			failed := false
			for entry in tier_list.items {
				bs, bok := value_as_bytes(entry)
				if !bok {
					continue
				}
				lossy, lok := bytes_to_lossy_string(bs, allocator)
				if !lok {
					failed = true
					break
				}
				_, cok := append_clean_url(&tier, &seen, trimmed(lossy), TRACKER_SCHEMES, allocator)
				if len(lossy) > 0 {
					delete(lossy, allocator)
				}
				if !cok {
					failed = true
					break
				}
			}
			if failed {
				destroy_partial_tiers(tiers, tier, seen, allocator)
				return nil, false
			}
			if len(tier) > 0 {
				_, aerr := append(&tiers, tier[:])
				if aerr != nil {
					destroy_partial_tiers(tiers, tier, seen, allocator)
					return nil, false
				}
			} else {
				delete(tier)
			}
		}
	}
	if len(tiers) > 0 {
		result := tiers[:]
		delete(seen)
		return result, true
	}
	// Fall back to the single announce url.
	tier := make([dynamic]string, allocator)
	if bs, ok := dict_get_bytes(root, "announce"); ok {
		lossy, lok := bytes_to_lossy_string(bs, allocator)
		if !lok {
			destroy_partial_tiers(tiers, tier, seen, allocator)
			return nil, false
		}
		_, cok := append_clean_url(&tier, &seen, trimmed(lossy), TRACKER_SCHEMES, allocator)
		if len(lossy) > 0 {
			delete(lossy, allocator)
		}
		if !cok {
			destroy_partial_tiers(tiers, tier, seen, allocator)
			return nil, false
		}
	}
	if len(tier) > 0 {
		_, aerr := append(&tiers, tier[:])
		if aerr != nil {
			destroy_partial_tiers(tiers, tier, seen, allocator)
			return nil, false
		}
	} else {
		delete(tier)
	}
	result := tiers[:]
	delete(seen)
	if len(result) == 0 {
		delete(tiers)
		return nil, true
	}
	return result, true
}

clean_string_tiers :: proc(input: [][]string, allocator: mem.Allocator) -> ([][]string, bool) {
	tiers := make([dynamic][]string, allocator)
	seen := make([dynamic]string, allocator)
	for in_tier in input {
		tier := make([dynamic]string, allocator)
		failed := false
		for url in in_tier {
			_, cok := append_clean_url(&tier, &seen, trimmed(url), TRACKER_SCHEMES, allocator)
			if !cok {
				failed = true
				break
			}
		}
		if failed {
			destroy_partial_tiers(tiers, tier, seen, allocator)
			return nil, false
		}
		if len(tier) > 0 {
			_, aerr := append(&tiers, tier[:])
			if aerr != nil {
				destroy_partial_tiers(tiers, tier, seen, allocator)
				return nil, false
			}
		} else {
			delete(tier)
		}
	}
	result := tiers[:]
	delete(seen)
	if len(result) == 0 {
		delete(tiers)
		return nil, true
	}
	return result, true
}

root_web_seeds :: proc(root: ^Dict, allocator: mem.Allocator) -> ([]string, bool) {
	out := make([dynamic]string, allocator)
	seen := make([dynamic]string, allocator)
	raw_single, is_single := dict_get_bytes(root, "url-list")
	sources: []Value = nil
	if is_single {
		lossy, lok := bytes_to_lossy_string(raw_single, allocator)
		if !lok {
			destroy_dyn_strings(out, allocator)
			delete(seen)
			return nil, false
		}
		_, cok := append_clean_url(&out, &seen, trimmed(lossy), WEB_SCHEMES, allocator)
		if len(lossy) > 0 {
			delete(lossy, allocator)
		}
		if !cok {
			destroy_dyn_strings(out, allocator)
			delete(seen)
			return nil, false
		}
		delete(seen)
		if len(out) == 0 {
			return nil, true
		}
		return out[:], true
	}
	if list, ok := dict_get_list(root, "url-list"); ok {
		sources = list.items
	}
	for entry in sources {
		bs, bok := value_as_bytes(entry)
		if !bok {
			continue
		}
		lossy, lok := bytes_to_lossy_string(bs, allocator)
		if !lok {
			destroy_dyn_strings(out, allocator)
			delete(seen)
			return nil, false
		}
		_, cok := append_clean_url(&out, &seen, trimmed(lossy), WEB_SCHEMES, allocator)
		if len(lossy) > 0 {
			delete(lossy, allocator)
		}
		if !cok {
			destroy_dyn_strings(out, allocator)
			delete(seen)
			return nil, false
		}
	}
	delete(seen)
	if len(out) == 0 {
		return nil, true
	}
	return out[:], true
}

// text_field returns a trimmed free-text field, at most MAX_TEXT_RUNES
// runes, or nil when empty/absent. Lossy UTF-8 like the Rust reference.
text_field :: proc(root: ^Dict, key: string, allocator: mem.Allocator) -> (Maybe(string), bool) {
	bs, ok := dict_get_bytes(root, key)
	if !ok {
		return nil, true
	}
	lossy, lok := bytes_to_lossy_string(bs, allocator)
	if !lok {
		return nil, false
	}
	defer if len(lossy) > 0 {
		delete(lossy, allocator)
	}
	cut := rune_prefix(lossy, MAX_TEXT_RUNES)
	t := trimmed(cut)
	if t == "" {
		return nil, true
	}
	cloned, cerr := strings.clone(t, allocator)
	if cerr != nil {
		return nil, false
	}
	return cloned, true
}

rune_prefix :: proc(s: string, max_runes: int) -> string {
	count := 0
	for _, idx in s {
		if count >= max_runes {
			return s[:idx]
		}
		count += 1
	}
	return s
}

