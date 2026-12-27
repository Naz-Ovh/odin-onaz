#+build !freestanding
#+build !js

package multipart

import "core:testing"

// Every first split position must preserve fields, file metadata and file bytes.
@(test)
test_upload_every_split_position :: proc(t: ^testing.T) {
	boundary := "upload-boundary"
	body, bin := build_standard_body(boundary)
	defer delete(body)
	defer delete(bin)
	for size in 1 ..< len(body) {
		parts, ok := feed_stream(t, body[:], boundary, size)
		if ok {
			expect_standard_parts(t, parts[:], bin[:])
		}
		collected_destroy(&parts)
	}
}
