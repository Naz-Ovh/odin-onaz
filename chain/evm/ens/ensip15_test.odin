package ens

import "core:encoding/json"
import "core:log"
import "core:os"
import "core:testing"
import types "onaz:chain/evm/types"

ENSIP15_TESTS :: #config(ENSIP15_TESTS, "")

@(private, require_results)
json_array_value :: proc(v: json.Value) -> ([]json.Value, bool) {
	switch x in v {
	case json.Array:
		return x[:], true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Object:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
json_object_value :: proc(v: json.Value) -> (json.Object, bool) {
	switch x in v {
	case json.Object:
		return x, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Array:
		return nil, false
	}
	return nil, false
}

@(private)
Embedded_Case :: struct {
	input: string,
	want:  string,
	error: bool,
}

@(private)
EMBEDDED_CASES := [?]Embedded_Case{
	{"\u24C2\uFE0F", "m", false},
		{"\U0001F3B5", "\U0001F3B5", false},
		{"\U0001F4BF", "\U0001F4BF", false},
		{"\U0001F7F0", "\U0001F7F0", false},
		{"\U0001FA8F", "\U0001FA8F", false},
		{"\U0001F646\u200D\u2640", "\U0001F646\u200D\u2640", false},
		{"\U0001F6B5\U0001F3FD\u200D\u2642", "\U0001F6B5\U0001F3FD\u200D\u2642", false},
		{"\U0001F9D1\U0001F3FB\u200D\U0001FAEF\u200D\U0001F9D1\U0001F3FE", "\U0001F9D1\U0001F3FB\u200D\U0001FAEF\u200D\U0001F9D1\U0001F3FE", false},
		{"\U0001F31D\uFE0F", "\U0001F31D", false},
		{"\U0001F51F\uFE0F", "\U0001F51F", false},
		{"\U0001F9D0\uFE0F", "\U0001F9D0", false},
		{"\U0001F486\U0001F3FD\u200D\u2640\uFE0F", "\U0001F486\U0001F3FD\u200D\u2640", false},
		{"\U0001F468\U0001F3FE\u200D\u2764\uFE0F\u200D\U0001F468\U0001F3FB", "\U0001F468\U0001F3FE\u200D\u2764\u200D\U0001F468\U0001F3FB", false},
		{"\U0001F1EE\U0001F1F3106", "\U0001F1EE\U0001F1F3106", false},
		{"\U0001F499tradingpost\U0001F499", "\U0001F499tradingpost\U0001F499", false},
		{"\U0001F1EA\U0001F1FA965", "\U0001F1EA\U0001F1FA965", false},
		{"\u2022\U0001F9DF\u200D\u2642\uFE0F", "\u2022\U0001F9DF\u200D\u2642", false},
		{"france\u2764\uFE0F\u200D\U0001F525", "france\u2764\u200D\U0001F525", false},
		{"-1\uFE0F\u20E31\uFE0F\u20E36\uFE0F\u20E3", "-1\u20E31\u20E36\u20E3", false},
		{"-0\uFE0F\u20E30\uFE0F\u20E30\uFE0F\u20E32\uFE0F\u20E3", "-0\u20E30\u20E30\u20E32\u20E3", false},
		{"\U0001F646\U0001F3FB\u200D\u2640\U000131DA\U000E0155\U0001301F\U0001306D\U00013450\uFE01\U00013440\U000E0164\U000E015F", "\U0001F646\U0001F3FB\u200D\u2640\U000131DA\U0001301F\U0001306D\U00013450\U00013440", false},
		{"\U00010F54\U00010F34\U000E0115\U000E0193\U00010F52", "\U00010F54\U00010F34\U00010F52", false},
		{"\U00011684\U0001169C\U000116A7\U000116A1\U000E013A\U0001169A\U000116C5\U000116B4\U0001168C\U0001169A\U000116B4\U000116A6\U000116AC\U0001169B\U00011693\U000E01CB\U00011694\U000116A4\U000116C4\U00011684\U000116AB", "\U00011684\U0001169C\U000116A7\U000116A1\U0001169A\U000116C5\U000116B4\U0001168C\U0001169A\U000116B4\U000116A6\U000116AC\U0001169B\U00011693\U00011694\U000116A4\U000116C4\U00011684\U000116AB", false},
		{"\U00011EF2\U000E013F\U00011EE7\U000E01AB\U00011EEF\U00011EF0\U00011EE2\U00011EE1", "\U00011EF2\U00011EE7\U00011EEF\U00011EF0\U00011EE2\U00011EE1", false},
		{"\U0002D4A4\U0002D86B\u6404\U0002F858\u2F01\U000257BE\U00025A75\U0002BC72\U0002D3DC\U000277BE\U000E01AA\U0002F9DD\U000E012D\U000E016B\U00026C8E\uF9E4\U00025729\U0001F9CE\U0001F3FF\u200D\u2642", "\U0002D4A4\U0002D86B\u6404\u58AC\u4E28\U000257BE\U00025A75\U0002BC72\U0002D3DC\U000277BE\U000208DE\U00026C8E\u7406\U00025729\U0001F9CE\U0001F3FF\u200D\u2642", false},
		{"\U000103BD\U000103CF\U000103BC\U000103BA\U000103A3\U000E01B4\U000103D4\U000103C0\U000103BF\U000103B4\U000103D1\U0001F3C3\U0001F3FF\u200D\u2642\uFE0F\U000E01EB\U000103D0\U000103B7\U000E0126\U000E0144\U0001FA94\uFE0F\U000103B9\U000103BD\U000103D2\U0001F58D\U000103B8\U000103CA\U000E01ED\U000103BF\U000103A4\U000103AB\U000103A7", "\U000103BD\U000103CF\U000103BC\U000103BA\U000103A3\U000103D4\U000103C0\U000103BF\U000103B4\U000103D1\U0001F3C3\U0001F3FF\u200D\u2642\U000103D0\U000103B7\U0001FA94\U000103B9\U000103BD\U000103D2\U0001F58D\U000103B8\U000103CA\U000103BF\U000103A4\U000103AB\U000103A7", false},
		{"\U00011090\U000110AB\U000110B8\u096F\U000110B1\U0001BCA0\U000110A7\U00011080", "\U00011090\U000110AB\U000110B8\u096F\U000110B1\U000110A7\U00011080", false},
		{"\U0001192A\U00011903\U00011925\U000E0149\U0001192B\U00011918\U0001191B\U00011916\U00011941\U00011932\U0001192B\U00011900\U00011951\U00011903\U000E01B7\U0001191A\U00011910\U00011920\U00011943\U00011903\U00011906", "\U0001192A\U00011903\U00011925\U0001192B\U00011918\U0001191B\U00011916\U00011941\U00011932\U0001192B\U00011900\U00011951\U00011903\U0001191A\U00011910\U00011920\U00011943\U00011903\U00011906", false},
		{"\U00011F2E\uFE04\U000E0180", "\U00011F2E", false},
		{"\U0002E9B8\U0002F966\U00023D55\U000290F1\u5E49\U0002F8AC\U0002EBBA\U0002F9AD\U00026BBC\U00028C9A\u6A18\U0001F14D\U0002961D", "\U0002E9B8\u7CD2\U00023D55\U000290F1\u5E49\u61B2\U0002EBBA\U00026F2C\U00026BBC\U00028C9A\u6A18ss\U0002961D", false},
		{"bRAnTlY.eTh", "brantly.eth", false},
		{"\u06F3\u06F3\u06F1\u06F1\u06F3", "\u0663\u0663\u0661\u0661\u0663", false},
		{"\u06F7\u06F8\u0666\u06F0\u06F3", "\u0667\u0668\u0666\u0660\u0663", false},
		{"\u0666\u0665\u06F7", "\u0666\u0665\u0667", false},
		{"\u06F0\u06F4\u06F0\u06F0", "\u0660\u06F4\u0660\u0660", false},
		{"012's", "012\u2019s", false},
		{"09\u201311\u20132001", "09-11-2001", false},
		{"\u06F0\u06F0\u06F5", "\u0660\u0660\u06F5", false},
		{"27's", "27\u2019s", false},
		{"o'brien\u2019s", "o\u2019brien\u2019s", false},
		{"\u22126666", "-6666", false},
		{"\u06F0\u06F0\u06F0\u06F2\u0660", "\u0660\u0660\u0660\u0662\u0660", false},
		{"\u221242069", "-42069", false},
		{"\u06F8\u06F8\u06F8\u06F9", "\u0668\u0668\u0668\u0669", false},
		{"\u06F4\u06F2\u06F6", "\u06F4\u0662\u06F6", false},
		{"\u06F0\u0665\u0665\u0665\u0665\u06F0", "\u0660\u0665\u0665\u0665\u0665\u0660", false},
		{"\u20130069", "-0069", false},
		{"\u06F5\u06F3\u06F6", "\u06F5\u0663\u06F6", false},
		{"\u06F0\u06F0\u0664\u06F8\u06F8", "\u0660\u0660\u0664\u0668\u0668", false},
		{"o'doherty", "o\u2019doherty", false},
		{"he's", "he\u2019s", false},
		{"garyvaynerchuk's", "garyvaynerchuk\u2019s", false},
		{"ol'dirtybastard", "ol\u2019dirtybastard", false},
		{"luke's", "luke\u2019s", false},
		{"kenneth's", "kenneth\u2019s", false},
		{"\uFFE5168", "\u00A5168", false},
		{"\u06F6\u06F4\u06F9", "\u06F6\u06F4\u0669", false},
		{"\u06F0\u06F1\u06F0\u06F1\u06F1", "\u0660\u0661\u0660\u0661\u0661", false},
		{"\u07A1\u06F3\u0784\uFDFD\uFE01\u0781\u0785\u0786", "\u07A1\u0663\u0784\uFDFD\u0781\u0785\u0786", false},
		{"\u2D43\u2D35\u2D6F", "\u2D43\u2D35\u2D61", false},
		{"\u00F6bb.at", "\u00F6bb.at", false},
		{"\u2611", "\u2611", false},
		{"\u26BE", "\u26BE", false},
		{"\u2935", "\u2935", false},
		{"\u516B\u3007\u4E94", "\u516B\u3007\u4E94", false},
		{"tylerfoust\u2716foustlings", "tylerfoust\u2716foustlings", false},
		{"\u0669\u0661\u0661\u0669", "\u0669\u0661\u0661\u0669", false},
		{"654\u00B0", "654\u00B0", false},
		{"a\u2660k\u2660", "a\u2660k\u2660", false},
		{"\u7F51\u7EDC\u6E38\u620F", "\u7F51\u7EDC\u6E38\u620F", false},
		{"\u5E2D\u5377\u7684\u53F0\u98CE\u5C06\u9646\u5730\u6DF9\u6CA1", "\u5E2D\u5377\u7684\u53F0\u98CE\u5C06\u9646\u5730\u6DF9\u6CA1", false},
		{"\u0661\u0660\u0668\u0666", "\u0661\u0660\u0668\u0666", false},
		{"\u2581\u2583\u2585\u2587\u2588\u2587\u2585\u2583\u2581", "\u2581\u2583\u2585\u2587\u2588\u2587\u2585\u2583\u2581", false},
		{"mosc\u00FA", "mosc\u00FA", false},
		{"\u0660\u0668\u0668\u0668\u0668\u0660", "\u0660\u0668\u0668\u0668\u0668\u0660", false},
		{"\u20226325", "\u20226325", false},
		{"\u20220031", "\u20220031", false},
		{"bible\u2019s", "bible\u2019s", false},
		{"\u03BEth\u03BErscan", "\u03BEth\u03BErscan", false},
		{"\u8CB3\u96F6\u7396", "\u8CB3\u96F6\u7396", false},
		{"\u20228873", "\u20228873", false},
		{"01\u202201", "01\u202201", false},
		{"\u0627\u0644\u0633\u0627\u0644\u0645", "\u0627\u0644\u0633\u0627\u0644\u0645", false},
		{"0x\uD314\uD314\uC601", "0x\uD314\uD314\uC601", false},
		{"\uC774\uBC31\uAD6C\uC2ED\uC774", "\uC774\uBC31\uAD6C\uC2ED\uC774", false},
		{"\u0663\u0665\u0662\u0664", "\u0663\u0665\u0662\u0664", false},
		{"\u4E00\u4F70\u4E00\u5341\u4E00", "\u4E00\u4F70\u4E00\u5341\u4E00", false},
		{"debt\u2019s", "debt\u2019s", false},
		{"\u27E0\u2019s", "\u27E0\u2019s", false},
		{"\u2600\u26C5\u26C8\u26C5\u2600", "\u2600\u26C5\u26C8\u26C5\u2600", false},
		{"vitalik.eth", "vitalik.eth", false},
		{"ur-ngmi", "ur-ngmi", false},
		{"data-store", "data-store", false},
		{"egypt-1", "egypt-1", false},
		{"_3304", "_3304", false},
		{"baby-banana-deployer", "baby-banana-deployer", false},
		{"ethan's", "ethan\u2019s", false},
		{"$MCD", "$mcd", false},
		{" ", "", true},
		{".", "", true},
		{".eth", "", true},
		{"eth.", "", true},
		{"...eth", "", true},
		{"\uFF0E", "", true},
		{"\u25CC\u0308bb.at", "", true},
		{"\u24EB\u24EC\u24ED\u24EE\u24EF\u24F0\u24F1\u24F2\u24F3\u24F4\u24FF", "", true},
		{"\u24F5\u24F6\u24F7\u24F8\u24F9\u24FA\u24FB\u24FC\u24FD\u24FE", "", true},
		{"\u278A\u278B\u278C\u278D\u278E\u278F\u2790\u2791\u2792\u2793", "", true},
		{"\u2776\u2777\u2778\u2779\u277A\u277B\u277C\u277D\u277E\u277F", "", true},
		{"\U0001F150\U0001F151\U0001F152\U0001F153\U0001F154\U0001F155\U0001F156\U0001F157\U0001F158\U0001F159\U0001F15A\U0001F15B\U0001F15C\U0001F15D\U0001F15E\U0001F15F\U0001F160\U0001F161\U0001F162\U0001F163\U0001F164\U0001F165\U0001F166\U0001F167\U0001F168\U0001F169", "", true},
		{" ", "", true},
		{"test\u200D", "", true},
		{"'a", "", true},
		{"l\u00B7l", "", true},
		{"a_b", "", true},
		{"\u0303", "", true},
		{"\U0001F4A9\u0303", "", true},
		{"\u00E0\u00E1\u00E2\u00E3\u0101\u00E4\u00E5\u0103\u01D6", "", true},
		{"\u0622\u064D\u064D", "", true},
		{"\U0001F1E6", "", true},
		{"\U0001F1E6\U0001F1E6", "", true},
		{"xn--ls8h", "", true},
		{"te--st", "", true},
		{"\U0001F4A9\u200D\U0001F4A9", "", true},
		{"\U0001F469\uFE0E\U0001F3FD\u200D\u2695\uFE0F", "", true},
		{"\U0001F3F3\uFE0E\u200D\U0001F308", "", true},
		{"\U0001F3F4\U000E0077\U000E0074\U000E0066\U000E007F", "", true},
		{"\u13AB\u13E6\u13A5", "", true},
		{"0\u0445", "", true},
		{"\u0000", "", true},
		{"\u2D0B", "", true},
		{"\U00010928\U0001F44C\U0001F3FC\U00010936\U0001F9D1\U0001F3FE\u200D\U0001E295\U0001F9B3\U00010936\U0001092C\U0001BCA0\U00010937\U0001FA80\uFE0F\U00010937\uFE03\U00010921\U000E014E\U00010929\U000E019A\U000E0163\U0001092D\U00010935\U00010930\U00010935\U00010924\U000E01DC\U0001092C\U0001092C\U000E0118\U0001092F\U00010923\U000E011A\U00010928", "", true},
		{"\u0328", "", true},
		{"\U000E0148\u1772\u07CE\U0001F9DD\u200D\u2640", "", true},
		{"\U00011073\U00016AD7\U000E01C7\U00016AEB", "", true},
		{".", "", true},
		{"\u17D4", "", true},
		{"\u03B1\u03B1\u03B2", "", true},
		{"\U00010321\U0001F471\U0001F3FF\u200D\u2642\uFE0F", "", true},
		{"8-\u2014-8", "", true},
		{"xn--qq7d", "", true},
		{"xn--os9h", "", true},
		{"lq_pl", "", true},
		{"cat_lover", "", true},
		{"420_", "", true},
		{"$\u0660\u0660\u0669\u0669", "", true},
		{"\u1C56\u1C7A\u1C79\U000E0145\u1C5B\u1C6C\u1C76\U000E01B0\u1C5A\U00010FB8\u1C7D\u1C65\u1C7B\u1C57\U000E0156\u1C5B\U000E01D1\U000E017D\U000E0168\u1C5B\u1C71\U000E018A\u1C6D\u1C54\U000E01B5\u1C78\u1C61\u1C7D\u1C7A\u1C58\u1C65\u1C73\u1C62\u1C6F\U0001F9D2\U0001F3FD", "", true},
		{"\U00010537\U000E01EA\U000118CC\U0001054E", "", true},
		{"\uFE0F\uFE0F\uFE0F\uFE0F\uFE0F", "", true},
}

@(test)
test_ensip15_embedded_subset :: proc(t: ^testing.T) {
	rows := 0
	for c in EMBEDDED_CASES {
		rows += 1
		got, err := normalize(c.input, context.allocator)
		if c.error {
			testing.expectf(t, err != .None, "normalize(%q) = %q, want error", c.input, got)
			if err == .None {
				delete(got)
			}
			continue
		}
		testing.expectf(t, err == .None, "normalize(%q) error %v, want %q", c.input, err, c.want)
		if err == .None {
			testing.expectf(t, got == c.want, "normalize(%q) = %q, want %q", c.input, got, c.want)
			delete(got)
		}
	}
	testing.expectf(t, rows >= 140, "expected at least 140 embedded ENSIP-15 cases, got %d", rows)
}

@(test)
test_ensip15_full_file :: proc(t: ^testing.T) {
	if len(ENSIP15_TESTS) == 0 {
		log.warn("ENSIP-15 tests.json skipped: pass -define:ENSIP15_TESTS=<path to tests.json> to run the full official suite")
		return
	}
	data, read_err := os.read_entire_file(ENSIP15_TESTS, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "cannot read ENSIP15_TESTS %q: %v", ENSIP15_TESTS, read_err)
		return
	}
	defer delete(data)
	root, jerr := json.parse_bytes(data, .JSON, true, context.allocator)
	if jerr != .None {
		testing.expectf(t, false, "cannot parse ENSIP15_TESTS %q: %v", ENSIP15_TESTS, jerr)
		return
	}
	defer json.destroy_value(root, context.allocator)
	entries, is_array := json_array_value(root)
	if !is_array {
		testing.expectf(t, false, "ENSIP15_TESTS %q: root is not an array", ENSIP15_TESTS)
		return
	}
	rows := 0
	failures := 0
	for entry in entries {
		obj, is_object := json_object_value(entry)
		if !is_object {
			if failures < 5 {
				log.errorf("tests.json entry is not an object")
			}
			failures += 1
			continue
		}
		if _, is_version := obj["validated"]; is_version {
			continue
		}
		name_value, has_name := obj["name"]
		name := ""
		name_ok := false
		switch x in name_value {
		case json.String:
			name = string(x)
			name_ok = true
		case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		}
		if !has_name || !name_ok {
			continue
		}
		rows += 1
		want_error := false
		if error_value, has_error := obj["error"]; has_error {
			switch x in error_value {
			case json.Boolean:
				want_error = bool(x)
			case json.Null, json.Integer, json.Float, json.String, json.Array, json.Object:
			}
		}
		want := name
		if norm_value, has_norm := obj["norm"]; has_norm {
			switch x in norm_value {
			case json.String:
				want = string(x)
			case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
			}
		}
		got, err := normalize(name, context.allocator)
		if want_error {
			if err == .None {
				failures += 1
				if failures <= 5 {
					log.errorf("tests.json case %d: normalize(%q) = %q, want error", rows, name, got)
				}
				delete(got)
			}
			continue
		}
		if err != .None {
			failures += 1
			if failures <= 5 {
				log.errorf("tests.json case %d: normalize(%q) error %v, want %q", rows, name, err, want)
			}
			continue
		}
		if got != want {
			failures += 1
			if failures <= 5 {
				log.errorf("tests.json case %d: normalize(%q) = %q, want %q", rows, name, got, want)
			}
		}
		delete(got)
	}
	testing.expectf(t, rows > 30000, "expected the full ENSIP-15 suite, got %d rows", rows)
	testing.expectf(t, failures == 0, "ENSIP-15 tests.json: %d of %d cases failed (first failures logged above)", failures, rows)
	if failures == 0 {
		log.infof("ENSIP-15 tests.json: %d rows passed", rows)
	}
}

@(test)
test_ensip15_error_details :: proc(t: ^testing.T) {
	cases := [?]struct {
		input:       string,
		code:        Error,
		label_index: int,
		cp_index:    int,
		cp:          rune,
	}{
		{"\u0303", .Leading_Combining_Mark, 0, 0, '\u0303'},
		{"a.foo bar", .Disallowed_Character, 1, 3, ' '},
		{"eth.", .Empty_Label, 1, -1, 0},
		{"'a", .Fenced_Leading, 0, 0, '\u2019'},
		{"a''b", .Fenced_Adjacent, 0, 2, '\u2019'},
		{"a'", .Fenced_Trailing, 0, 1, '\u2019'},
		{"\U0001F4A9\u0303", .Combining_Mark_After_Emoji, 0, 1, '\u0303'},
		{"\u0430", .Whole_Script_Confusable, 0, 0, '\u0430'},
		{"a_b", .Invalid_Underscore_Position, 0, 1, '_'},
		{"ab--cd", .Invalid_Hyphen_Position, 0, 2, '-'},
		{"\u0622\u064D\u064D", .Duplicate_NSM, 0, 2, '\u064D'},
		{"\u0627\u064B\u064C\u064D\u064E\u064F\u0650", .Excessive_NSM, 0, 1, '\u064B'},
	}
	for c in cases {
		got, detail := normalize_detailed(c.input, context.allocator)
		testing.expectf(t, detail.code == c.code, "normalize(%q) code %v, want %v", c.input, detail.code, c.code)
		testing.expectf(t, detail.label_index == c.label_index, "normalize(%q) label_index %d, want %d", c.input, detail.label_index, c.label_index)
		testing.expectf(t, detail.cp_index == c.cp_index, "normalize(%q) cp_index %d, want %d", c.input, detail.cp_index, c.cp_index)
		testing.expectf(t, detail.cp == c.cp, "normalize(%q) cp %U, want %U", c.input, detail.cp, c.cp)
		if detail.code == .None {
			delete(got)
		}
	}
	_, invalid_detail := normalize_detailed("\xFF", context.allocator)
	testing.expect_value(t, invalid_detail.code, Error.Invalid_UTF8)
}

@(test)
test_ensip15_beautify :: proc(t: ^testing.T) {
	cases := [?]struct {
		input: string,
		want:  string,
	}{
		{"\u03BE\u03BE", "\u039E\u039E"},
		{"\u039E\u03BE", "\u039E\u039E"},
		{"\U0001F4A9", "\U0001F4A9\uFE0F"},
		{"\U0001F4A9\uFE0E", "\U0001F4A9\uFE0F"},
		{"0\u20E3", "0\uFE0F\u20E3"},
		{"\u03C8\u03BE", "\u03C8\u03BE"},
		{"\u03BE.\u03BE", "\u039E.\u039E"},
	}
	for c in cases {
		got, err := beautify(c.input, context.allocator)
		testing.expectf(t, err == .None, "beautify(%q) error %v", c.input, err)
		if err == .None {
			testing.expectf(t, got == c.want, "beautify(%q) = %q, want %q", c.input, got, c.want)
			delete(got)
		}
	}
}

@(test)
test_ensip15_low_level :: proc(t: ^testing.T) {
	mapped, is_mapped := mapped_cps('A')
	testing.expect(t, is_mapped && len(mapped) == 1 && mapped[0] == 'a')
	testing.expect(t, is_valid_cp('a') && !is_valid_cp(' '))
	testing.expect(t, is_ignored_cp('\uFE0E'))
	testing.expect(t, is_combining_mark('\u0303') && is_nsm_cp('\u064D'))
	testing.expect_value(t, group_index_of('a'), 0)
	greek_idx := -1
	for idx in 0 ..< script_group_count() {
		group, ok := script_group(idx)
		testing.expect(t, ok)
		if group.name == "Greek" {
			greek_idx = idx
		}
	}
	testing.expect(t, greek_idx > 0 && group_has_cp(greek_idx, '\u03B1'))
	whole_idx, is_confused := whole_of_confused('\u0430')
	testing.expect(t, is_confused)
	members := whole_members(whole_idx)
	found_latin_a := false
	for member in members {
		if member == 'a' {
			found_latin_a = true
		}
	}
	testing.expect(t, found_latin_a)

	consumed, canonical, is_emoji := consume_emoji([]rune{'\U0001F4A9'})
	testing.expect(t, is_emoji && consumed == 1 && len(canonical) == 2 && canonical[1] == '\uFE0F')
	_, _, no_emoji := consume_emoji([]rune{'a'})
	testing.expect(t, !no_emoji)

	input := []rune{'A', '\U0001F4A9', '\uFE0F', ' '}
	tokens, terr := tokenize_label(input, context.allocator)
	testing.expect_value(t, terr, Error.None)
	testing.expect_value(t, len(tokens), 3)
	if len(tokens) == 3 {
		testing.expect_value(t, tokens[0].kind, Token_Kind.Mapped)
		testing.expect_value(t, tokens[1].kind, Token_Kind.Emoji)
		testing.expect_value(t, tokens[1].input_len, 2)
		testing.expect_value(t, tokens[2].kind, Token_Kind.Disallowed)
	}
	delete(tokens, context.allocator)
}

@(test)
test_ensip15_namehash_unicode :: proc(t: ^testing.T) {
	upper, uerr := namehash("\u00D6BB.AT")
	lower, lerr := namehash("\u00F6bb.at")
	testing.expect_value(t, uerr, Error.None)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, upper, lower)

	lh_upper, lh_uerr := labelhash("\u00D6BB")
	lh_lower, lh_lerr := labelhash("\u00F6bb")
	testing.expect_value(t, lh_uerr, Error.None)
	testing.expect_value(t, lh_lerr, Error.None)
	testing.expect_value(t, lh_upper, lh_lower)

	// namehash("poop.eth") composed by hand from labelhash values.
	node := types.HASH_ZERO
	labels := [?]string{"eth", "\U0001F4A9"}
	for label in labels {
		lh, herr := labelhash(label)
		testing.expect_value(t, herr, Error.None)
		node = types.keccak256_multi(node[:], lh[:])
	}
	got, gerr := namehash("\U0001F4A9.eth")
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, got, node)

	_, bad_err := namehash("\U0001F4A9\u0303.eth")
	testing.expect_value(t, bad_err, Error.Combining_Mark_After_Emoji)
}

@(test)
test_ensip15_label_aliases :: proc(t: ^testing.T) {
	via_alias, aerr := normalize_name("VITALIK.ETH", context.allocator)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, via_alias, "vitalik.eth")
	delete(via_alias)

	label, lerr := normalize_label("\u00D6BB", context.allocator)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, label, "\u00F6bb")
	delete(label)

	empty, eerr := normalize_label("", context.allocator)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, empty, "")
}
