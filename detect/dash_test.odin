package detect

import "core:strings"
import "core:testing"

@(test)
test_dash_durations :: proc(t: ^testing.T) {
	cases := []struct {
		text: string,
		want: f64,
		ok:   bool,
	}{
		{"PT634.566S", 634.566, true},
		{"P0Y0M0DT0H3M30.000S", 210.0, true},
		{"PT0H12M14.000S", 734.0, true},
		{"PT9M57S", 597.0, true},
		{"P1DT1S", 86401.0, true},
		{"PT", 0.0, true},
		{"12", 0, false},
		{"PT5", 0, false},
	}
	for c in cases {
		got, ok := parse_duration_iso(c.text)
		testing.expect(t, ok == c.ok)
		if ok {
			expect_near(t, got, c.want, 1e-9)
		}
	}
}

@(test)
test_dash_templates :: proc(t: ^testing.T) {
	a := fill_template("$RepresentationID$/s_$Number%05d$.m4s", "v1", 42, 0, 0)
	testing.expect_value(t, a, "v1/s_00042.m4s")
	free_string(a)
	b := fill_template("t$Time$-$Bandwidth$$$", "x", 1, 800, 9000)
	testing.expect_value(t, b, "t9000-800$")
	free_string(b)
	c := fill_template("$Number%04d$.m4s", "x", 7, 0, 0)
	testing.expect_value(t, c, "0007.m4s")
	free_string(c)
	d := fill_template("$Unknown$/a", "x", 1, 0, 0)
	testing.expect_value(t, d, "$Unknown$/a")
	free_string(d)
}

DASH_AKAMAI :: `<MPD mediaPresentationDuration="PT634.566S" type="static" xmlns="urn:mpeg:dash:schema:mpd:2011">
 <BaseURL>./</BaseURL>
 <Period>
  <AdaptationSet mimeType="video/mp4" contentType="video">
   <SegmentTemplate duration="120" timescale="30" media="$RepresentationID$/$RepresentationID$_$Number$.m4v" startNumber="1" initialization="$RepresentationID$/$RepresentationID$_0.m4v"/>
   <Representation id="v720" codecs="avc1.64001f" bandwidth="4952892" width="1280" height="720"/>
   <Representation id="v1080" codecs="avc1.640028" bandwidth="9914554" width="1920" height="1080"/>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4" contentType="audio">
   <SegmentTemplate duration="192512" timescale="48000" media="$RepresentationID$/$RepresentationID$_$Number$.m4a" startNumber="1" initialization="$RepresentationID$/$RepresentationID$_0.m4a"/>
   <Representation id="a64" codecs="mp4a.40.5" bandwidth="67071"/>
   <Representation id="a128" codecs="mp4a.40.2" bandwidth="128000"/>
  </AdaptationSet>
 </Period>
</MPD>`

@(test)
test_dash_number_template :: proc(t: ^testing.T) {
	base := "https://cdn.example/bbb/bbb.mpd?tok=1"
	mpd, err := parse_mpd(base, DASH_AKAMAI)
	testing.expect(t, err == nil)
	defer mpd_destroy(mpd)
	testing.expect(t, !mpd.is_dynamic)
	v := mpd_representation(mpd, "v720")
	testing.expect(t, v != nil && v.kind == .Video)
	testing.expect(t, v.height == 720)
	seg, is_seg := v.addressing.(Segments_Addressing)
	testing.expect(t, is_seg && seg.has_init)
	testing.expect_value(t, seg.init.url, "https://cdn.example/bbb/v720/v720_0.m4v")
	testing.expect_value(t, len(seg.media), 159)
	testing.expect_value(t, seg.media[0].url, "https://cdn.example/bbb/v720/v720_1.m4v")
	testing.expect_value(t, seg.media[158].url, "https://cdn.example/bbb/v720/v720_159.m4v")
	expect_near(t, seg.media[158].duration, 2.566, 0.01)
	total := 0.0
	for s in seg.media {
		total += s.duration
	}
	expect_near(t, total, 634.566, 0.05)
	da := mpd_default_audio(mpd)
	testing.expect(t, da != nil && da.id == "a128")
	best := mpd_best(mpd, .Video)
	testing.expect(t, best != nil && best.id == "v1080")
	choices := dash_choices(mpd, base)
	defer dash_choices_destroy(choices)
	testing.expect_value(t, len(choices), 2)
	testing.expect_value(t, choices[0].url, "https://cdn.example/bbb/bbb.mpd?tok=1#selected_id=v720")
	testing.expect_value(t, choices[0].audio, "https://cdn.example/bbb/bbb.mpd?tok=1#selected_id=a128")
	testing.expect_value(t, choices[0].menu_ext, "MP4")
	manifest, id, has_id := parse_entry_url(choices[1].url)
	defer free_string(manifest)
	defer free_string(id)
	testing.expect_value(t, manifest, "https://cdn.example/bbb/bbb.mpd?tok=1")
	testing.expect(t, has_id && id == "v1080")
	testing.expect_value(t, rep_container_ext(v^), "mp4")
	a64 := mpd_representation(mpd, "a64")
	testing.expect_value(t, rep_container_ext(a64^), "m4a")
}

@(test)
test_dash_timeline_base_urls_and_protection :: proc(t: ^testing.T) {
	text := `<?xml version="1.0"?>
<MPD type="static" mediaPresentationDuration="PT20S">
 <BaseURL>https://media.example/root/</BaseURL>
 <Period duration="PT20S">
  <BaseURL>p1/</BaseURL>
  <AdaptationSet contentType="video" mimeType="video/webm">
   <ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011" value="cenc"/>
   <SegmentTemplate timescale="1000" media="$RepresentationID$/$Time$.webm" initialization="$RepresentationID$/init.webm">
<SegmentTimeline><S t="0" d="4000" r="2"/><S d="3000"/><S d="2500" r="-1"/></SegmentTimeline>
   </SegmentTemplate>
   <Representation id="v" bandwidth="1000000" height="480" codecs="av01.0.04M.08"><BaseURL>v/</BaseURL></Representation>
  </AdaptationSet>
 </Period>
</MPD>`
	mpd, err := parse_mpd("https://x.example/a.mpd", text)
	testing.expect(t, err == nil)
	defer mpd_destroy(mpd)
	v := mpd_representation(mpd, "v")
	testing.expect(t, v != nil && v.protected && rep_is_av1(v^))
	menu_ext := rep_menu_ext(v^, false)
	defer free_string(menu_ext)
	testing.expect_value(t, menu_ext, "MKV")
	seg, is_seg := v.addressing.(Segments_Addressing)
	testing.expect(t, is_seg)
	wants := []string{"0.webm", "4000.webm", "8000.webm", "12000.webm", "15000.webm", "17500.webm"}
	testing.expect_value(t, len(seg.media), len(wants))
	for i in 0 ..< len(wants) {
		name := seg.media[i].url
		if slash := strings.last_index_byte(name, '/'); slash >= 0 {
			name = name[slash + 1:]
		}
		testing.expect_value(t, name, wants[i])
	}
	testing.expect_value(t, seg.media[0].url, "https://media.example/root/p1/v/v/0.webm")
}

@(test)
test_dash_segment_base_list_and_multi_period :: proc(t: ^testing.T) {
	text := `<MPD type="static" mediaPresentationDuration="PT10S">
 <Period id="a" duration="PT6S">
  <AdaptationSet mimeType="video/mp4">
   <Representation id="hd" bandwidth="2000000" height="720" codecs="avc1.4d401f">
<BaseURL>DASH_720.mp4</BaseURL>
<SegmentBase indexRange="836-1371"><Initialization range="0-835"/></SegmentBase>
   </Representation>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4">
   <Representation id="aud" bandwidth="128000" codecs="mp4a.40.2"><BaseURL>DASH_AUDIO_128.mp4</BaseURL></Representation>
  </AdaptationSet>
 </Period>
 <Period id="b">
  <AdaptationSet mimeType="video/mp4">
   <SegmentList timescale="10" duration="20">
<Initialization sourceURL="init.mp4"/>
<SegmentURL media="s1.mp4"/><SegmentURL mediaRange="100-199"/>
   </SegmentList>
   <Representation id="other" bandwidth="1900000" height="720"/>
  </AdaptationSet>
 </Period>
</MPD>`
	mpd, err := parse_mpd("https://v.example/x/DASHPlaylist.mpd", text)
	testing.expect(t, err == nil)
	defer mpd_destroy(mpd)
	testing.expect_value(t, len(mpd.periods), 2)
	expect_near(t, mpd.periods[1].start, 6.0, 1e-9)
	testing.expect(t, mpd.periods[1].duration != nil)
	expect_near(t, mpd.periods[1].duration.?, 4.0, 1e-9)
	hd := mpd_representation(mpd, "hd")
	indexed, is_indexed := hd.addressing.(Indexed_Addressing)
	testing.expect(t, is_indexed)
	testing.expect_value(t, indexed.url, "https://v.example/x/DASH_720.mp4")
	testing.expect(t, indexed.init != nil && indexed.init.?.first == 0 && indexed.init.?.last == 835)
	testing.expect(t, indexed.index.first == 836 && indexed.index.last == 1371)
	aud := mpd_representation(mpd, "aud")
	file_a, is_file := aud.addressing.(File_Addressing)
	testing.expect(t, is_file && file_a.url == "https://v.example/x/DASH_AUDIO_128.mp4")
	other := mpd_representation(mpd, "other")
	seg, is_seg := other.addressing.(Segments_Addressing)
	testing.expect(t, is_seg && seg.has_init)
	testing.expect_value(t, seg.init.url, "https://v.example/x/init.mp4")
	testing.expect(t, seg.media[1].range != nil && seg.media[1].range.?.length == 100 && seg.media[1].range.?.offset == 100)
	testing.expect_value(t, seg.media[1].url, "https://v.example/x/DASHPlaylist.mpd")
	expect_near(t, seg.media[0].duration, 2.0, 1e-9)
	track := mpd_track_ids(mpd, "hd")
	defer string_list_destroy(track)
	testing.expect_value(t, len(track), 2)
	testing.expect(t, track[0] == "hd" && track[1] == "other")
	audio_mpd, aerr := parse_mpd("https://a.example/m.mpd", `<MPD type="static" mediaPresentationDuration="PT3S"><Period><AdaptationSet mimeType="audio/webm"><Representation id="o" bandwidth="96000" codecs="opus"><BaseURL>o.webm</BaseURL></Representation></AdaptationSet></Period></MPD>`)
	testing.expect(t, aerr == nil)
	defer mpd_destroy(audio_mpd)
	choices := dash_choices(audio_mpd, "https://a.example/m.mpd")
	defer dash_choices_destroy(choices)
	testing.expect_value(t, len(choices), 1)
	testing.expect(t, choices[0].audio_only && !choices[0].has_audio)
	testing.expect_value(t, choices[0].menu_ext, "OGG")
}

@(test)
test_dash_dynamic_is_reported :: proc(t: ^testing.T) {
	mpd, err := parse_mpd("https://l.example/live.mpd", `<MPD type="dynamic" availabilityStartTime="2020-01-01T00:00:00Z"><Period start="PT0S"><AdaptationSet mimeType="video/mp4"><SegmentTemplate media="$Number$.m4s" timescale="1" duration="2"/><Representation id="1" bandwidth="1"/></AdaptationSet></Period></MPD>`)
	testing.expect(t, err == nil)
	defer mpd_destroy(mpd)
	testing.expect(t, mpd.is_dynamic)
}

@(test)
test_dash_sidx_box :: proc(t: ^testing.T) {
	data := make([dynamic]u8)
	defer delete(data)
	append(&data, 0, 0, 0, 8, 'f', 'r', 'e', 'e')
	body := make([dynamic]u8)
	defer delete(body)
	append(&body, 0, 0, 0, 0)
	write_be32(&body, 1)
	write_be32(&body, 1000)
	write_be32(&body, 0)
	write_be32(&body, 0)
	append(&body, 0, 0, 0, 2)
	write_be32(&body, 5000)
	write_be32(&body, 2000)
	write_be32(&body, 0x90000000)
	write_be32(&body, 4000)
	write_be32(&body, 1500)
	write_be32(&body, 0x90000000)
	write_be32(&data, u32(len(body) + 8))
	append(&data, 's', 'i', 'd', 'x')
	append(&data, ..body[:])
	end := u64(100 + len(data))
	refs, err := sidx_segments(data[:], 100)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(refs), 2)
	testing.expect(t, refs[0].length == 5000 && refs[0].offset == end)
	expect_near(t, refs[0].duration, 2.0, 1e-9)
	testing.expect(t, refs[1].length == 4000 && refs[1].offset == end + 5000)
	expect_near(t, refs[1].duration, 1.5, 1e-9)
	sidx_refs_destroy(refs)
	free_data := []u8{0, 0, 0, 8, 'f', 'r', 'e', 'e'}
	bad_refs, bad_err := sidx_segments(free_data, 0)
	testing.expect(t, bad_err != nil)
	sidx_refs_destroy(bad_refs)
}

write_be32 :: proc(data: ^[dynamic]u8, v: u32) {
	append(data, byte(v >> 24), byte(v >> 16), byte(v >> 8), byte(v))
}

@(test)
test_dash_mpd_sniffing :: proc(t: ^testing.T) {
	testing.expect(t, looks_like_mpd("\xef\xbb\xbf<?xml version=\"1.0\"?><MPD>"))
	testing.expect(t, !looks_like_mpd("#EXTM3U\n"))
}

@(test)
test_xml_document :: proc(t: ^testing.T) {
	doc, err := xml_parse_document("\ufeff<?xml version=\"1.0\"?>\n<!-- c --><!DOCTYPE x [<!ENTITY a \"b\">]><dash:MPD a='1' xmlns:dash=\"urn\" b=\"x &amp; y\"><BaseURL> http://h/a?x=1&amp;y=2 </BaseURL><P><![CDATA[<raw>]]></P><E/><F g=\"&#x41;&#66;\"/></dash:MPD>trailing")
	testing.expect(t, err == nil)
	defer xml_element_destroy(doc)
	testing.expect_value(t, doc.name, "MPD")
	testing.expect(t, xml_attr(&doc, "a") == "1")
	testing.expect(t, xml_attr(&doc, "b") == "x & y")
	base_el := xml_first(&doc, "BaseURL")
	testing.expect(t, base_el != nil && trim_space(base_el.text) == "http://h/a?x=1&y=2")
	p_el := xml_first(&doc, "P")
	testing.expect(t, p_el != nil && p_el.text == "<raw>")
	e_el := xml_first(&doc, "E")
	testing.expect(t, e_el != nil)
	f_el := xml_first(&doc, "F")
	testing.expect(t, f_el != nil && xml_attr(f_el, "g") == "AB")
	_, bad1 := xml_parse_document("<a><b></a>")
	testing.expect(t, bad1 != nil)
	_, bad2 := xml_parse_document("<a>")
	testing.expect(t, bad2 != nil)
	_, bad3 := xml_parse_document("no xml")
	testing.expect(t, bad3 != nil)
}
