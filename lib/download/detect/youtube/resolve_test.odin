package youtube

import "base:runtime"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"

@(test)
test_split_datasync_and_string_value :: proc(t: ^testing.T) {
	page_id, user_id, has_page, has_user := split_datasync("P||U")
	testing.expect(t, has_page && has_user, "datasync both")
	testing.expect_value(t, page_id, "P")
	testing.expect_value(t, user_id, "U")
	_, user2, _, has_user2 := split_datasync("U||")
	testing.expect(t, !has_user2 || user2 == "U", "datasync user")
	testing.expect_value(t, user2, "U")
	_, _, _, has_any := split_datasync("||")
	testing.expect(t, !has_any, "empty datasync")
	html := "x \"encryptedHostFlags\":\"AB=C\", \"jsUrl\":\"\\/s\\/player\\/0229cd64\\/base.js\""
	ehf, _ := string_value_after(html, "\"encryptedHostFlags\":", context.temp_allocator)
	testing.expect_value(t, ehf, "AB=C")
	js_url, _ := string_value_after(html, "\"jsUrl\":", context.temp_allocator)
	testing.expect_value(t, js_url, "/s/player/0229cd64/base.js")
	_, missing := string_value_after(html, "\"nope\":", context.temp_allocator)
	testing.expect(t, !missing, "nope should miss")
}

fake_page :: proc(json_text: string) -> Page_Data {
	return Page_Data{
		video_id = "jNQXAC9IVRw",
		player_response = json_text,
		user_agent = "BrowserUA",
		po_token = "POT",
	}
}

@(test)
test_resolve_page_response_without_solver_work :: proc(t: ^testing.T) {
	json_text := "{\"videoDetails\":{\"videoId\":\"jNQXAC9IVRw\",\"title\":\"T\",\"lengthSeconds\":\"19\"},\"streamingData\":{\"adaptiveFormats\":[{\"itag\":134,\"url\":\"https://h/videoplayback?itag=134&sig=A\",\"contentLength\":\"100\",\"fps\":30},{\"itag\":140,\"url\":\"https://h/videoplayback?itag=140&sig=B\",\"contentLength\":\"10\",\"audioTrack\":{\"audioIsDefault\":true}},{\"itag\":140,\"url\":\"https://h/videoplayback?itag=140&sig=C&dub\",\"contentLength\":\"11\",\"audioTrack\":{\"audioIsDefault\":false}},{\"itag\":137,\"url\":\"https://h/videoplayback?itag=137&sig=D&live=1\"},{\"itag\":248}]},\"captions\":{\"playerCaptionsTracklistRenderer\":{\"captionTracks\":[{\"baseUrl\":\"https://www.youtube.com/api/timedtext?lang=en\",\"languageCode\":\"en\"}]}}}"
	options := Resolve_Options{network = false}
	video, err := resolve_video(fake_page(json_text), options, context.temp_allocator)
	testing.expect_value(t, err, Youtube_Error.None)
	testing.expect_value(t, video.title, "T")
	length, _ := video.length_seconds.(u64)
	testing.expect_value(t, length, u64(19))
	testing.expect_value(t, len(video.choices), 1)
	choice := video.choices[0]
	testing.expect_value(t, choice.label, "quality 360p")
	size, _ := choice.size.(u64)
	testing.expect_value(t, size, u64(110))
	testing.expect_value(t, choice.video.user_agent, "BrowserUA")
	testing.expect_value(t, choice.video.url, "https://h/videoplayback?itag=134&sig=A&pot=POT")
	audio, has_audio := choice.audio.(Yt_Stream)
	testing.expect(t, has_audio, "audio expected")
	testing.expect_value(t, audio.url, "https://h/videoplayback?itag=140&sig=B&pot=POT")
	testing.expect_value(t, len(video.captions), 1)
	testing.expect_value(t, len(video.attempts), 1)
	testing.expect_value(t, video.attempts[0].usable, 3)
	testing.expect_value(t, len(video.player_id), 0)
}

@(test)
test_resolve_unsolvable_n_hides_formats :: proc(t: ^testing.T) {
	json_text := "{\"streamingData\":{\"formats\":[{\"itag\":18,\"url\":\"https://h/videoplayback?itag=18&n=abc&sig=X\"}]}}"
	options := Resolve_Options{network = false}
	video, err := resolve_video(fake_page(json_text), options, context.temp_allocator)
	testing.expect_value(t, err, Youtube_Error.None)
	testing.expect_value(t, len(video.choices), 0)
	testing.expect_value(t, len(video.attempts), 1)
	testing.expect_value(t, video.attempts[0].usable, 0)
	testing.expect_value(t, video.attempts[0].error, "no player JS known")
	_, err2 := resolve_video(Page_Data{}, options, context.temp_allocator)
	testing.expect_value(t, err2, Youtube_Error.No_Video_Id)
}

// --- Drive ---

drive_test_body :: proc(t: ^testing.T) -> string {
	inner_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&inner_b, "{\"streamingData\":{\"formats\":[{\"itag\":18,\"url\":\"")
	strings.write_string(&inner_b, drive_url_for(18))
	strings.write_string(&inner_b, "\",\"mimeType\":\"video/mp4\",\"approxDurationMs\":\"2884475\"},{\"itag\":22,\"url\":\"")
	strings.write_string(&inner_b, drive_url_for(22))
	strings.write_string(&inner_b, "\",\"mimeType\":\"video/mp4\",\"approxDurationMs\":\"2884475\"}],\"adaptiveFormats\":[{\"itag\":134,\"url\":\"")
	strings.write_string(&inner_b, drive_url_for(134))
	strings.write_string(&inner_b, "\",\"mimeType\":\"video/mp4\",\"contentLength\":\"43697971\",\"initRange\":{\"start\":\"0\",\"end\":\"702\"}},{\"itag\":136,\"url\":\"")
	strings.write_string(&inner_b, drive_url_for(136))
	strings.write_string(&inner_b, "\",\"mimeType\":\"video/mp4\",\"contentLength\":\"95000000\"},{\"itag\":140,\"url\":\"")
	strings.write_string(&inner_b, drive_url_for(140))
	strings.write_string(&inner_b, "\",\"mimeType\":\"audio/mp4\",\"contentLength\":\"46000000\"}]},\"videoDetails\":{\"videoId\":\"1D8UbaxW5qPJBTvcZWalq0Wc0alxpKGkW\"}}")
	inner := strings.to_string(inner_b)
	escaped_b := strings.builder_make(context.temp_allocator)
	json_escape_into(&escaped_b, inner)
	body_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&body_b, "{\"mediaStreamingData\":{\"transcodeAvailabilityState\":{\"state\":\"AVAILABLE\"},\"serializedHouseBrandPlayerResponse\":\"")
	strings.write_string(&body_b, strings.to_string(escaped_b))
	strings.write_string(&body_b, "\"}}")
	_ = t
	return strings.to_string(body_b)
}

drive_url_for :: proc(itag: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "https://rr5---sn-x.c.drive.google.com/videoplayback?id=3e5f&itag=")
	write_u64_builder(&b, u64(itag))
	strings.write_string(&b, "&source=webdrive&mime=video/mp4&sparams=expire&sig=AB&lsig=CD")
	return strings.to_string(b)
}

@(test)
test_drive_video :: proc(t: ^testing.T) {
	body := drive_test_body(t)
	video, ok := drive_video(body, "UA", Menu_Options{}, context.temp_allocator)
	testing.expect(t, ok, "drive video expected")
	testing.expect_value(t, video.video_id, "1D8UbaxW5qPJBTvcZWalq0Wc0alxpKGkW")
	testing.expect_value(t, len(video.title), 0)
	found_pair := false
	for choice in video.choices {
		if choice.video.itag == 136 {
			found_pair = true
			audio, _ := choice.audio.(Yt_Stream)
			testing.expect_value(t, audio.itag, u32(140))
		}
		testing.expect_value(t, choice.video.user_agent, "UA")
	}
	testing.expect(t, found_pair, "136 pair expected")

	unsigned, _ := strings.replace_all(body, "sig=AB&lsig=CD", "n=xyz", context.temp_allocator)
	_, ok2 := drive_video(unsigned, "UA", Menu_Options{}, context.temp_allocator)
	testing.expect(t, !ok2, "unsigned drive formats should be skipped")
	_, ok3 := drive_video("{}", "UA", Menu_Options{}, context.temp_allocator)
	testing.expect(t, !ok3, "empty drive body should fail")
	_, ok4 := drive_video("not json", "UA", Menu_Options{}, context.temp_allocator)
	testing.expect(t, !ok4, "bad drive body should fail")
}

// --- Loopback HTTP resolve ---

Loopback_Server :: struct {
	listen:    net.TCP_Socket,
	allocator: runtime.Allocator,
	requests:  [dynamic]string,
	failed:    bool,
	count:     int,
}

loopback_respond :: proc(server: ^Loopback_Server, client: net.TCP_Socket, request: string) -> bool {
	body := ""
	if strings.contains(request, "/iframe_api") {
		body = "/s/player/0229cd64/player_ias.vflset/en_US/base.js"
	} else if strings.contains(request, "/embed/") {
		body = "{\"embeddedPlayerEncryptedContext\":\"EPC\",\"encryptedHostFlags\":\"EHF\",\"VISITOR_DATA\":\"VIS\",\"jsUrl\":\"\\/s\\/player\\/0229cd64\\/player_es6.vflset\\/en_US\\/base.js\"}"
	} else if strings.contains(request, "/s/player/") {
		body = FAKE_PLAYER
	} else if strings.contains(request, "/youtubei/v1/player") {
		body = "{\"videoDetails\":{\"videoId\":\"jNQXAC9IVRw\",\"title\":\"Loop\",\"lengthSeconds\":\"19\"},\"streamingData\":{\"adaptiveFormats\":[{\"itag\":137,\"signatureCipher\":\"s=SSS%3D&sp=sig&url=https%3A%2F%2Fh%2Fvideoplayback%3Fitag%3D137%26n%3DNNN\",\"contentLength\":\"1000\",\"fps\":30},{\"itag\":140,\"url\":\"https://h/videoplayback?itag=140&sig=B&n=MMM\",\"contentLength\":\"10\"}]}}"
	} else {
		body = "{}"
	}
	head_b := strings.builder_make(server.allocator)
	strings.write_string(&head_b, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ")
	write_u64_builder(&head_b, u64(len(body)))
	strings.write_string(&head_b, "\r\nConnection: close\r\n\r\n")
	response, _ := strings.concatenate([]string{strings.to_string(head_b), body}, server.allocator)
	strings.builder_destroy(&head_b)
	defer delete(response, server.allocator)
	data := transmute([]byte)response
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(client, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

loopback_thread :: proc(data: rawptr) {
	server := (^Loopback_Server)(data)
	for server.count < 12 {
		client, _, aerr := net.accept_tcp(server.listen)
		if aerr != nil {
			server.failed = true
			return
		}
		request_b := strings.builder_make(server.allocator)
		buf: [8192]byte
		total := 0
		content_length := 0
		for {
			n, rerr := net.recv_tcp(client, buf[:])
			if rerr != nil || n <= 0 {
				break
			}
			total += n
			strings.write_string(&request_b, string(buf[:n]))
			text := strings.to_string(request_b)
			if idx := strings.index(text, "\r\n\r\n"); idx >= 0 {
				head := text[:idx]
				if cidx := strings.index(head, "Content-Length:"); cidx >= 0 {
					rest := strings.trim_left_space(head[cidx + len("Content-Length:"):])
					end := strings.index_byte(rest, '\r')
					if end >= 0 {
						rest = rest[:end]
					}
					parsed, _ := parse_u64_str(strings.trim_space(rest))
					content_length = int(parsed)
				}
				if total - (idx + 4) >= content_length {
					break
				}
			}
			if total > 1 << 20 {
				break
			}
		}
		if total == 0 {
			net.close(client)
			break
		}
		request_clone, _ := strings.clone(strings.to_string(request_b), server.allocator)
		append(&server.requests, request_clone)
		ok := loopback_respond(server, client, request_clone)
		strings.builder_destroy(&request_b)
		net.close(client)
		if !ok {
			server.failed = true
			return
		}
		server.count += 1
	}
}

@(test)
test_resolve_loopback_http :: proc(t: ^testing.T) {
	server := new(Loopback_Server, context.allocator)
	server.allocator = context.allocator
	server.requests = make([dynamic]string, 0, context.allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Address{127, 0, 0, 1}, port = 0})
	testing.expect(t, lerr == nil, "listen failed")
	server.listen = listen
	defer net.close(listen)
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound_endpoint failed")
	th := thread.create_and_start_with_data(rawptr(server), loopback_thread)
	origin_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&origin_b, "http://127.0.0.1:")
	write_u64_builder(&origin_b, u64(ep.port))
	origin := strings.to_string(origin_b)

	mock: Mock_Solver
	options := Resolve_Options{
		network = true,
		origin = origin,
		solver = Solver_Context{ctx = rawptr(&mock), eval = mock_eval},
	}
	page := Page_Data{
		video_id = "jNQXAC9IVRw",
		page_url = "https://www.youtube.com/watch?v=jNQXAC9IVRw",
		user_agent = "BrowserUA",
		sts = u32(20739),
	}
	video, err := resolve_video(page, options, context.temp_allocator)
	testing.expect_value(t, err, Youtube_Error.None)
	wake_socket, wake_err := net.dial_tcp_from_hostname_with_port_override("127.0.0.1", ep.port)
	if wake_err == nil {
		net.close(wake_socket)
	}
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, !server.failed, "loopback server failed")
	testing.expect_value(t, server.count, 3)
	if len(server.requests) >= 2 {
		testing.expect(t, strings.contains(server.requests[0], "/embed/jNQXAC9IVRw"), "embed request missing")
		testing.expect(t, strings.contains(server.requests[1], "/youtubei/v1/player"), "innertube request missing")
		testing.expect(t, strings.contains(server.requests[1], "\"videoId\":\"jNQXAC9IVRw\""), "innertube body missing video id")
	}
	testing.expect_value(t, video.title, "Loop")
	testing.expect_value(t, len(video.choices), 1)
	if len(video.choices) == 1 {
		testing.expect_value(t, video.choices[0].label, "quality 1080p HD")
		testing.expect_value(t, video.choices[0].video.url, "https://h/videoplayback?itag=137&n=solvedn1&sig=SOLVEDSIG")
		audio, _ := video.choices[0].audio.(Yt_Stream)
		testing.expect_value(t, audio.url, "https://h/videoplayback?itag=140&sig=B&n=solvedn2")
	}
	testing.expect_value(t, video.player_id, "0229cd64")
	testing.expect_value(t, mock.calls, 1)
	for request in server.requests {
		delete(request, context.allocator)
	}
	delete(server.requests)
	free(server, context.allocator)
}