package realtime

import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono"

// Pres_State is the app state of the presence tests, guarded by its own mutex.
Pres_State :: struct {
	mu:            sync.Mutex,
	app:           ^ono.App(Pres_State),
	opens:         int,
	closes:        int,
	identify_open: bool,
	join_in_open:  bool,
	close_in_open: bool,
	auto_topic:    string,
	big_me:        bool,
}

// Pr_Me is the presence value of the presence tests.
Pr_Me :: struct {
	v:   i64,
	tag: string,
}

// Pr_Join_In is the join_as and set_me request of the presence tests.
Pr_Join_In :: struct {
	topic: string,
	v:     i64,
	tag:   string,
}

// Pr_Me_Ack acknowledges one set_me outcome.
Pr_Me_Ack :: struct {
	ok: bool,
}

// pr_bump increments one callback counter of a presence test state.
pr_bump :: proc(st: ^Pres_State, what: string) {
	sync.mutex_lock(&st.mu)
	switch what {
	case "open":
		st.opens += 1
	case "close":
		st.closes += 1
	}
	sync.mutex_unlock(&st.mu)
}

// pr_count reads one callback counter of a presence test state.
pr_count :: proc(st: ^Pres_State, what: string) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	switch what {
	case "open":
		return st.opens
	case "close":
		return st.closes
	}
	return 0
}

// pr_open identifies or joins from open when the test asked for it, then may close at once.
pr_open :: proc(ws: ^ono.Ws(Pres_State)) {
	st := ws.app
	pr_bump(st, "open")
	id, has_id := ono.ws_param(ws, "id")
	if st.identify_open && has_id {
		_ = identify(ws, id)
	}
	if st.join_in_open {
		v: i64
		if has_id {
			if n, ok := strconv.parse_i64_of_base(id, 10); ok {
				v = n
			}
		}
		topic := st.auto_topic
		if len(topic) == 0 {
			topic = "room/7"
		}
		tag := "auto"
		pad := ""
		if st.big_me {
			p, perr := strings.repeat("x", 900)
			if perr == nil {
				pad = p
				tag = p
			}
		}
		_ = join_as(ws, topic, Pr_Me{v = v, tag = tag})
		if len(pad) > 0 {
			delete(pad)
		}
	}
	if st.close_in_open {
		ono.ws_close(ws, 4000, "bye in open")
	}
}

// pr_close counts closes of presence test connections.
pr_close :: proc(ws: ^ono.Ws(Pres_State), code: u16, reason: string) {
	_ = ws
	_ = code
	_ = reason
	pr_bump(ws.app, "close")
}

// pr_on_join_as joins with the presence value of the request and acknowledges the outcome.
pr_on_join_as :: proc(ws: ^ono.Ws(Pres_State), v: Pr_Join_In) {
	result := join_as(ws, v.topic, Pr_Me{v = v.v, tag = v.tag})
	_ = emit(ws, "joined", Rt_Joined{result = rt_join_result_name(result)})
}

// pr_on_join joins plainly and acknowledges the outcome.
pr_on_join :: proc(ws: ^ono.Ws(Pres_State), v: Pr_Join_In) {
	result := join(ws, v.topic)
	_ = emit(ws, "joined", Rt_Joined{result = rt_join_result_name(result)})
}

// pr_on_set_me sets the presence value and acknowledges the outcome.
pr_on_set_me :: proc(ws: ^ono.Ws(Pres_State), v: Pr_Join_In) {
	ok := set_me(ws, v.topic, Pr_Me{v = v.v, tag = v.tag})
	_ = emit(ws, "me", Pr_Me_Ack{ok = ok})
}

// pr_on_leave leaves one topic and acknowledges whether it was a member.
pr_on_leave :: proc(ws: ^ono.Ws(Pres_State), v: Pr_Join_In) {
	ok := leave(ws, v.topic)
	name := "no"
	if ok {
		name = "yes"
	}
	_ = emit(ws, "left", Rt_Joined{result = name})
}

// pr_on_identify identifies the connection and acknowledges its current user.
pr_on_identify :: proc(ws: ^ono.Ws(Pres_State), v: User_In) {
	ok := identify(ws, v.user)
	_ = emit(ws, "identified", User_Ack{ok = ok, user = user(ws)})
}

// pr_on_move acknowledges one sync move of the presence tests.
pr_on_move :: proc(ws: ^ono.Ws(Pres_State), v: Rt_Move) {
	_ = v
	_ = emit(ws, "ack", Rt_Ack{count = 1})
}

// pr_events registers the presence test handlers on one pattern.
pr_events :: proc(app: ^ono.App(Pres_State), pattern: string, opts: ono.Ws_Options) {
	events(app, pattern, Events(Pres_State) {
		on = {
			on("join_as", pr_on_join_as),
			on("join", pr_on_join),
			on("set_me", pr_on_set_me),
			on("identify", pr_on_identify),
			on("leave", pr_on_leave),
			on("move", pr_on_move),
		},
		open  = pr_open,
		close = pr_close,
	}, opts)
}

// pr_begin registers cfg on app, starts it and returns the running server.
pr_begin :: proc(
	t: ^testing.T,
	app: ^ono.App(Pres_State),
	cfg: Topic,
	opts: ono.Ws_Options,
	loops: int,
) -> (rs: ono.Running_Server(Pres_State), ok: bool) {
	app.state.app = app
	topic(app, "room/*", cfg)
	pr_events(app, "/live/fast", ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
	pr_events(app, "/live/slow", ono.Ws_Options{max_waiting = 2048})
	pr_events(app, "/live/:id", opts)
	testing.expectf(t, ono.app_error(app) == "", "unexpected problem: %s", ono.app_error(app))
	started, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expectf(t, err == .None, "start failed: %v", err)
	return started, err == .None
}

// pr_send_me sends one join_as or set_me request with a presence value.
pr_send_me :: proc(t: ^testing.T, c: ^Rt_Cli, event: string, topic: string, v: i64, tag: string) {
	v_text := rt_u64_text(u64(v))
	defer delete(v_text)
	text := strings.concatenate({`{"event":"`, event, `","data":{"topic":"`, topic, `","v":`, v_text, `,"tag":"`, tag, `"}}`})
	defer delete(text)
	rt_send_text(t, c, text)
}

// pr_send_identify sends one identify request.
pr_send_identify :: proc(t: ^testing.T, c: ^Rt_Cli, user_id: string) {
	text := strings.concatenate({`{"event":"identify","data":{"user":"`, user_id, `"}}`})
	defer delete(text)
	rt_send_text(t, c, text)
}

// Pr_Model_Entry is one member of a client-side presence model of the tests.
Pr_Model_Entry :: struct {
	user: string,
	me:   string,
}

// Pr_Model is the presence state one test client builds from you, members and presence frames.
Pr_Model :: struct {
	entries:        map[u64]Pr_Model_Entry,
	own_id:         u64,
	frames:         int,
	members_frames: int,
	biggest:        int,
	bad:            bool,
}

// pr_model_make makes one empty client model.
pr_model_make :: proc() -> Pr_Model {
	return Pr_Model{entries = make(map[u64]Pr_Model_Entry)}
}

// pr_model_clear drops every member of one model and frees its texts.
pr_model_clear :: proc(m: ^Pr_Model) {
	for _, entry in m.entries {
		if len(entry.user) > 0 {
			delete(entry.user)
		}
		if len(entry.me) > 0 {
			delete(entry.me)
		}
	}
	clear(&m.entries)
}

// pr_model_destroy frees one client model.
pr_model_destroy :: proc(m: ^Pr_Model) {
	pr_model_clear(m)
	delete(m.entries)
}

// pr_scan_string_end returns the index past the closing quote of the string at start.
pr_scan_string_end :: proc(text: string, start: int) -> int {
	i := start + 1
	for i < len(text) {
		if text[i] == '\\' {
			i += 2
			continue
		}
		if text[i] == '"' {
			return i + 1
		}
		i += 1
	}
	return len(text)
}

// pr_scan_value_end returns the index past the JSON value at start.
pr_scan_value_end :: proc(text: string, start: int) -> int {
	i := start
	for i < len(text) && text[i] == ' ' {
		i += 1
	}
	if i >= len(text) {
		return i
	}
	switch text[i] {
	case '"':
		return pr_scan_string_end(text, i)
	case '{', '[':
		depth := 0
		for i < len(text) {
			switch text[i] {
			case '"':
				i = pr_scan_string_end(text, i)
				continue
			case '{', '[':
				depth += 1
			case '}', ']':
				depth -= 1
				if depth == 0 {
					return i + 1
				}
			}
			i += 1
		}
		return len(text)
	case:
		for i < len(text) && text[i] != ',' && text[i] != ']' && text[i] != '}' && text[i] != ' ' {
			i += 1
		}
		return i
	}
}

// pr_unescape_json_string decodes one quoted JSON string token. The caller deletes the result.
pr_unescape_json_string :: proc(token: string) -> string {
	out: [dynamic]u8
	out.allocator = context.allocator
	defer delete(out)
	body := token
	if len(body) >= 2 && body[0] == '"' {
		body = body[1:len(body) - 1]
	}
	i := 0
	for i < len(body) {
		if body[i] != '\\' || i + 1 >= len(body) {
			_ = append(&out, body[i])
			i += 1
			continue
		}
		i += 1
		switch body[i] {
		case 'n':
			_ = append(&out, '\n')
		case 'r':
			_ = append(&out, '\r')
		case 't':
			_ = append(&out, '\t')
		case 'b':
			_ = append(&out, '\b')
		case 'f':
			_ = append(&out, '\f')
		case 'u':
			if i + 4 < len(body) {
				code, cok := strconv.parse_u64_of_base(body[i + 1:i + 5], 16)
				if cok && code < 128 {
					_ = append(&out, u8(code))
				} else {
					_ = append(&out, '?')
				}
				i += 4
			}
		case:
			_ = append(&out, body[i])
		}
		i += 1
	}
	cloned := strings.clone(string(out[:]))
	return cloned
}

// pr_field_string reads one string field of one member object. The caller deletes the result.
pr_field_string :: proc(obj: string, field: string) -> (string, bool) {
	key := strings.concatenate({`"`, field, `":`})
	defer delete(key)
	idx := strings.index(obj, key)
	if idx < 0 {
		return "", false
	}
	start := idx + len(key)
	for start < len(obj) && obj[start] == ' ' {
		start += 1
	}
	if start >= len(obj) || obj[start] != '"' {
		return "", false
	}
	end := pr_scan_string_end(obj, start)
	return pr_unescape_json_string(obj[start:end]), true
}

// pr_field_raw reads the raw JSON text of one field of one member object. The caller deletes it.
pr_field_raw :: proc(obj: string, field: string) -> (string, bool) {
	key := strings.concatenate({`"`, field, `":`})
	defer delete(key)
	idx := strings.index(obj, key)
	if idx < 0 {
		return "", false
	}
	start := idx + len(key)
	end := pr_scan_value_end(obj, start)
	raw := obj[start:end]
	for len(raw) > 0 && raw[0] == ' ' {
		raw = raw[1:]
	}
	return strings.clone(raw), true
}

// pr_model_add puts one parsed member in a model, checking the joined rules of the brief.
pr_model_add :: proc(t: ^testing.T, m: ^Pr_Model, obj: string, joined: bool) {
	id, id_ok := rt_field_u64(obj, "id")
	user_text, uok := pr_field_string(obj, "user")
	me_text, mok := pr_field_raw(obj, "me")
	if !id_ok || !uok || !mok {
		m.bad = true
		testing.expectf(t, false, "member object parses: %s", obj)
		if len(user_text) > 0 {
			delete(user_text)
		}
		if len(me_text) > 0 {
			delete(me_text)
		}
		return
	}
	_ = joined
	if old, exists := m.entries[id]; exists {
		if len(old.user) > 0 {
			delete(old.user)
		}
		if len(old.me) > 0 {
			delete(old.me)
		}
	}
	m.entries[id] = Pr_Model_Entry{user = user_text, me = me_text}
}

// pr_array_objects walks the objects of one JSON array section at start.
pr_array_objects :: proc(t: ^testing.T, m: ^Pr_Model, frame: string, section: string, joined: bool) {
	key := strings.concatenate({`"`, section, `":[`, ``})
	defer delete(key)
	idx := strings.index(frame, key)
	if idx < 0 {
		return
	}
	i := idx + len(key)
	for i < len(frame) {
		for i < len(frame) && (frame[i] == ' ' || frame[i] == ',') {
			i += 1
		}
		if i >= len(frame) || frame[i] == ']' {
			return
		}
		end := pr_scan_value_end(frame, i)
		obj := frame[i:end]
		id, id_ok := rt_field_u64(obj, "id")
		if joined && id_ok {
			if _, exists := m.entries[id]; exists {
				m.bad = true
				testing.expectf(t, false, "joined id %d twice", id)
			}
		}
		if !joined && id_ok {
			if _, exists := m.entries[id]; !exists {
				m.bad = true
				testing.expectf(t, false, "changed id %d unknown", id)
			}
		}
		pr_model_add(t, m, obj, joined)
		i = end
	}
}

// pr_array_left applies one left id array at start of a presence frame.
pr_array_left :: proc(t: ^testing.T, m: ^Pr_Model, frame: string) {
	key := `"left":[`
	idx := strings.index(frame, key)
	if idx < 0 {
		return
	}
	i := idx + len(key)
	for i < len(frame) {
		for i < len(frame) && (frame[i] == ' ' || frame[i] == ',') {
			i += 1
		}
		if i >= len(frame) || frame[i] == ']' {
			return
		}
		start := i
		for i < len(frame) && frame[i] >= '0' && frame[i] <= '9' {
			i += 1
		}
		id, ok := strconv.parse_u64_of_base(frame[start:i], 10)
		if !ok {
			return
		}
		if _, exists := m.entries[id]; !exists {
			m.bad = true
			testing.expectf(t, false, "left id %d unknown", id)
		} else {
			entry := m.entries[id]
			if len(entry.user) > 0 {
				delete(entry.user)
			}
			if len(entry.me) > 0 {
				delete(entry.me)
			}
			delete_key(&m.entries, id)
		}
	}
}

// pr_model_apply applies one frame to one client model.
pr_model_apply :: proc(t: ^testing.T, m: ^Pr_Model, frame: string) {
	if strings.contains(frame, `"event":"you"`) {
		if id, ok := rt_field_u64(frame, "id"); ok {
			m.own_id = id
		}
		return
	}
	if strings.contains(frame, `"event":"members"`) {
		m.frames += 1
		m.members_frames += 1
		if len(frame) > m.biggest {
			m.biggest = len(frame)
		}
		pr_model_clear(m)
		pr_array_objects(t, m, frame, "data", true)
		return
	}
	if strings.contains(frame, `"event":"presence"`) {
		m.frames += 1
		if strings.contains(frame, `"count":`) {
			return
		}
		pr_array_objects(t, m, frame, "joined", true)
		pr_array_objects(t, m, frame, "changed", false)
		pr_array_left(t, m, frame)
		return
	}
}

// pr_drain_client reads frames with a short timeout into one model until the client is quiet.
pr_drain_client :: proc(t: ^testing.T, c: ^Rt_Cli, m: ^Pr_Model, quiet: time.Duration) {
	_ = net.set_option(c.sock, .Receive_Timeout, quiet)
	for {
		opcode, payload, got := rt_read_frame(c)
		if !got {
			break
		}
		if opcode == 1 {
			pr_model_apply(t, m, string(payload))
		}
	}
	_ = net.set_option(c.sock, .Receive_Timeout, 15 * time.Second)
}

// pr_model_matches tells whether one model equals a members snapshot.
pr_model_matches :: proc(m: ^Pr_Model, list: []Member) -> bool {
	if len(m.entries) != len(list) {
		return false
	}
	for member in list {
		entry, exists := m.entries[member.id]
		if !exists || entry.user != member.user || entry.me != member.me {
			return false
		}
	}
	return true
}
