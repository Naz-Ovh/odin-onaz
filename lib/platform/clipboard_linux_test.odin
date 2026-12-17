#+build linux

package platform

import "core:testing"

@(test)
test_pick_text_mime_preference :: proc(t: ^testing.T) {
	mimes := []string{"image/png", "text/plain", "UTF8_STRING"}
	idx, ok := pick_text_mime(mimes)
	testing.expect(t, ok && mimes[idx] == "UTF8_STRING", "UTF8_STRING beats text/plain")
	mimes2 := []string{"text/plain;charset=utf-8", "UTF8_STRING"}
	idx2, ok2 := pick_text_mime(mimes2)
	testing.expect(t, ok2 && idx2 == 0, "charset utf-8 mime wins first")
	mimes3 := []string{"text/plain"}
	idx3, ok3 := pick_text_mime(mimes3)
	testing.expect(t, ok3 && idx3 == 0, "plain text mime accepted")
	_, ok4 := pick_text_mime([]string{"image/png", "text/uri-list"})
	testing.expect(t, !ok4, "no text mime means no pick")
	_, ok5 := pick_text_mime(nil)
	testing.expect(t, !ok5, "empty mime list means no pick")
}

@(test)
test_parse_uri_list_decodes :: proc(t: ^testing.T) {
	data := transmute([]u8)string("file:///home/a%20b.txt\r\nfile://localhost/etc/hosts\n# comment line\n\nfile:///a+b%2Bc.txt")
	bytes_buf: [256]u8
	paths: [8]string
	count, _, ok := parse_uri_list(data, bytes_buf[:], paths[:])
	testing.expect(t, ok && count == 3, "three URIs decoded")
	if count == 3 {
		testing.expect(t, paths[0] == "/home/a b.txt", "percent space decoded, CR stripped")
		testing.expect(t, paths[1] == "/etc/hosts", "localhost host stripped")
		testing.expect(t, paths[2] == "/a+b+c.txt", "literal plus kept, %2B decoded to plus")
	}
	uni := transmute([]u8)string("file:///tmp/%E2%9C%93.bin")
	count2, _, ok2 := parse_uri_list(uni, bytes_buf[:], paths[:])
	testing.expect(t, ok2 && count2 == 1 && paths[0] == "/tmp/\xe2\x9c\x93.bin", "utf8 percent bytes decoded")
}

@(test)
test_parse_uri_list_rejects :: proc(t: ^testing.T) {
	bytes_buf: [256]u8
	paths: [8]string
	bad := []string{
		"https://example.com/file",
		"http://example.com/file",
		"file://example.com/remote/path",
		"file:relative/path",
		"/just/a/path",
		"file:///bad%2",
		"file:///bad%zz",
		"file:///bad%00nul",
	}
	for line in bad {
		_, _, ok := parse_uri_list(transmute([]u8)string(line), bytes_buf[:], paths[:])
		testing.expect(t, !ok, "bad URI rejected as a whole")
	}
	_, _, ok_empty := parse_uri_list(transmute([]u8)string("# only a comment\n\n"), bytes_buf[:], paths[:])
	testing.expect(t, !ok_empty, "comment-only list yields no paths")
	two := transmute([]u8)string("file:///a\nfile:///b\n")
	one_path: [1]string
	_, _, ok_bounded := parse_uri_list(two, bytes_buf[:], one_path[:])
	testing.expect(t, !ok_bounded, "path count overflow rejects instead of truncating")
	small_bytes: [3]u8
	_, _, ok_bytes := parse_uri_list(two, small_bytes[:], paths[:])
	testing.expect(t, !ok_bytes, "byte overflow rejects instead of truncating")
}
