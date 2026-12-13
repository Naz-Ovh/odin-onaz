package detect

import "core:testing"

@(test)
test_url_resolve_table :: proc(t: ^testing.T) {
	cases := []struct {
		base, ref, want: string,
	}{
		{"https://cdn.example/path/master.m3u8?token=abc", "v720.m3u8", "https://cdn.example/path/v720.m3u8"},
		{"https://cdn.example/path/master.m3u8?token=abc", "https://other.example/v1080.m3u8", "https://other.example/v1080.m3u8"},
		{"https://cdn.example/path/master.m3u8?token=abc", "/abs/v.m3u8", "https://cdn.example/abs/v.m3u8"},
		{"https://cdn.example/path/master.m3u8?token=abc", "../up.m3u8", "https://cdn.example/up.m3u8"},
		{"https://cdn.example/path/master.m3u8?token=abc", "./v.m3u8?x=1", "https://cdn.example/path/v.m3u8?x=1"},
		{"https://cdn.example/path/master.m3u8?token=abc", "//other.example/v.m3u8", "https://other.example/v.m3u8"},
		{"https://x.example/a/b/c.mpd", "d/e.m4s", "https://x.example/a/b/d/e.m4s"},
		{"https://x.example/a/b/c.mpd?tok=1", "d.m4s", "https://x.example/a/b/d.m4s"},
	}
	for c in cases {
		got, err := resolve_url(c.base, c.ref)
		testing.expect(t, err == nil)
		testing.expect_value(t, got, c.want)
		free_string(got)
	}
}

@(test)
test_url_resolve_hls_bare_name_query :: proc(t: ^testing.T) {
	got, err := resolve_hls_url("https://cdn.example/path/master.m3u8?token=abc", "v720.m3u8")
	testing.expect(t, err == nil)
	testing.expect_value(t, got, "https://cdn.example/path/v720.m3u8?token=abc")
	free_string(got)
	got2, err2 := resolve_hls_url("https://cdn.example/path/master.m3u8?token=abc", "low/audio.m3u8")
	testing.expect(t, err2 == nil)
	testing.expect_value(t, got2, "https://cdn.example/path/low/audio.m3u8")
	free_string(got2)
	got3, err3 := resolve_url("https://cdn.example/path/master.m3u8?token=abc", "v720.m3u8")
	testing.expect(t, err3 == nil)
	testing.expect_value(t, got3, "https://cdn.example/path/v720.m3u8")
	free_string(got3)
}

@(test)
test_url_parts_and_ext :: proc(t: ^testing.T) {
	testing.expect_value(t, url_host("https://user:pw@Example.com:8443/a/b.mp4"), "Example.com")
	testing.expect_value(t, url_path("https://h/a/b.mp4?x=1#f"), "/a/b.mp4")
	fn := file_name_of_url("https://h/a/b.mp4?x=1")
	defer free_string(fn)
	testing.expect_value(t, fn, "b.mp4")
	testing.expect_value(t, container_of_url("https://h/a/v1080.m3u8"), "")
	testing.expect_value(t, container_of_url("https://h/a/seg.m4s"), "mp4")
	testing.expect_value(t, container_of_url("https://h/a/seg.ts"), "ts")
	_, bad := resolve_url("not a url", "x.m3u8")
	testing.expect(t, bad != nil)
}
