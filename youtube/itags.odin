package youtube

import "base:runtime"

// IDM's YouTube itag table: container, label, resolution class, codec
// rank, family, DRM flag and audio chain all come from here, as in IDM.
// Port of crates/fdm-youtube/src/itags/.

Itag_Row :: struct {
	itag:         u16,
	audio:        u16,
	family:       u8,
	res:          u8,
	rank:         u8,
	fps_or_alias: u16,
	pair:         bool,
	drm:          bool,
	container:    string,
	label:        string,
}

AUDIO_RES :: u8(0x20)
PM_RES :: u8(0x1e)

itag_is_audio :: proc "contextless" (row: Itag_Row) -> bool {
	return row.res >= AUDIO_RES
}

itag_is_adaptive :: proc "contextless" (row: Itag_Row) -> bool {
	return row.itag > 0x80
}

// itag_lookup returns the row of itag, or false for an unknown itag.
itag_lookup :: proc(itag: u32) -> (Itag_Row, bool) {
	for row in ITAG_TABLE {
		if u32(row.itag) == itag {
			return row, true
		}
	}
	return {}, false
}

// itag_audio_chain follows the +4 links from video.audio until 0 or an
// unknown itag (bounded against cycles).
itag_audio_chain :: proc(video: Itag_Row, allocator: runtime.Allocator) -> []Itag_Row {
	chain := make([dynamic]Itag_Row, 0, allocator)
	next := u32(video.audio)
	left := len(ITAG_TABLE)
	for left > 0 {
		left -= 1
		row, ok := itag_lookup(next)
		if !ok {
			break
		}
		next = u32(row.audio)
		append(&chain, row)
	}
	return chain[:]
}