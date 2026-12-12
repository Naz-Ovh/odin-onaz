package batch

// The rows of IDM's "Download All Links" window (dialog 228,
// CGetAllLinksFromIEDlg), built the way its constructor builds them
// (FUN_004c2c10). Pure port of crates/fdm-batch links.rs. Rows borrow
// their strings from the links they were built from, so a rows result
// is only a slice to free with destroy_rows; the links stay owned by
// the caller.

import "core:mem"
import "core:strings"

// The IDM extension marks an <img src> link by putting this before the
// alt text.
IMAGE_PREFIX :: "<<<=IDMTRANSMITIMGPREFIX=>>>"

// ... and a Flash video link by putting this before its title.
FLV_PREFIX :: "<<<=IDMTRANSMITFLVPREFIX=>>>"

// Who opened the window (IDM's caller modes 0, 1, 2, 3, 5).
Mode :: enum {
	Links,
	Batch,
	Clipboard_Watch,
	Clipboard,
	Import,
}

// mode_starts_checked: batch rows start ticked; every other mode starts
// with none ticked.
mode_starts_checked :: proc "contextless" (m: Mode) -> bool {
	return m == .Batch
}

mode_folds_repeats :: proc "contextless" (m: Mode) -> bool {
	return m != .Batch
}

// One link handed to the window. text and token are borrowed; has_text
// and has_token say whether they are present (Rust's Option<String>).
Link :: struct {
	url:       string,
	text:      string,
	has_text:  bool,
	image:     bool,
	token:     string,
	has_token: bool,
}

// One row of the window. url, text and token borrow from the Link it
// came from. repeat_of is the index of the earlier row whose address
// this one repeats, valid only when has_repeat_of is set.
Row :: struct {
	url:           string,
	text:          string,
	has_text:      bool,
	image:         bool,
	flv:           bool,
	repeat_of:     int,
	has_repeat_of: bool,
	has_repeats:   bool,
	token:         string,
	has_token:     bool,
}

// shown_at_start: shown when the window opens, a first occurrence that
// is not an image (images and repeats wait for their "Hide ..." box to
// be cleared).
shown_at_start :: proc "contextless" (r: Row) -> bool {
	return !r.has_repeat_of && !r.image
}

// url_key is the address without its #fragment: repeats are found by
// this, byte for byte. It borrows from url.
url_key :: proc(url: string) -> string {
	if at := strings.index_byte(url, '#'); at >= 0 {
		return url[:at]
	}
	return url
}

// rows builds the window's rows, in the order the links came, and
// reports whether any address repeats (IDM enables "Hide repeated
// files" only then). Repeated addresses are folded into their first
// row, except in batch mode (each file of a batch is its own row).
// The returned slice is owned and freed with destroy_rows; its strings
// borrow from links.
rows :: proc(links: []Link, mode: Mode, allocator := context.allocator) -> ([]Row, bool, Batch_Error) {
	out := make([dynamic]Row, allocator)
	repeats := false
	for link in links {
		text, has_text, image, flv := read_link_text(link)
		repeat_of := 0
		has_repeat_of := false
		if mode_folds_repeats(mode) {
			key := url_key(link.url)
			for i in 0 ..< len(out) {
				if !out[i].has_repeat_of && url_key(out[i].url) == key {
					repeat_of = i
					has_repeat_of = true
					break
				}
			}
		}
		if has_repeat_of {
			out[repeat_of].has_repeats = true
			repeats = true
		}
		_, aerr := append(&out, Row{
			url = link.url,
			text = text,
			has_text = has_text,
			image = image,
			flv = flv,
			repeat_of = repeat_of,
			has_repeat_of = has_repeat_of,
			token = link.token,
			has_token = link.has_token,
		})
		if aerr != nil {
			discard_rows(out, allocator)
			return nil, false, .Out_Of_Memory
		}
	}
	return out[:], repeats, .None
}

// destroy_rows frees the slice rows returned. The row strings borrow
// from the caller's links and are not freed.
destroy_rows :: proc(list: []Row, allocator := context.allocator) {
	if len(list) > 0 {
		delete(list, allocator)
	}
}

discard_rows :: proc(list: [dynamic]Row, allocator: mem.Allocator) {
	if len(list) > 0 {
		destroy_rows(list[:], allocator)
		return
	}
	delete(list)
}

// read_link_text strips the IDM extension's prefixes: an image's alt, or
// a Flash video's title without its trailing .flv. The returned text
// borrows from the link.
read_link_text :: proc(link: Link) -> (text: string, has_text: bool, image: bool, flv: bool) {
	if !link.has_text {
		return "", false, link.image, false
	}
	if strings.has_prefix(link.text, IMAGE_PREFIX) {
		return link.text[len(IMAGE_PREFIX):], true, true, false
	}
	if strings.has_prefix(link.text, FLV_PREFIX) {
		title := link.text[len(FLV_PREFIX):]
		if strings.has_suffix(title, ".flv") {
			title = title[:len(title) - len(".flv")]
		}
		return title, true, link.image, true
	}
	return link.text, true, link.image, false
}