package ono

import "core:mem"
import "core:sync"
import "core:time"
import wc "onaz:net/ws/codec"

// Ws_App is the app-level state of WebSocket routes: whether the app (or a mounted app) has one,
// which loops serve it, the rooms of ws_room and the shared compressor of published messages.
@(private)
Ws_App :: struct {
	allocator:           mem.Allocator,
	mutex:               sync.Mutex, // Guards active and loops.
	own:                 bool, // The app itself registered a ws route.
	own_compress:        bool,
	enabled:             bool, // This app or a mounted app has a ws route.
	compress:            bool, // Some route of this tree wants permessage-deflate.
	all:                 [dynamic]^Ws_App, // This app and every mounted app that has a ws route.
	active:              [dynamic]^Ws_Loop, // Running loops that serve this app.
	loops:               [dynamic]^Ws_Loop, // Control blocks owned by this app until app_destroy.
	rooms_mu:            sync.Mutex,
	rooms:               map[string]^Ws_Room_Info,
	topics_mu:           sync.Mutex,
	topic_patterns_n:    u32, // Atomic count of tree patterns on the tree root; zero skips the ruled publish path.
	topic_patterns:      [dynamic]^Ws_Topic_Pattern,
	topic_patterns_all:  [dynamic]^Ws_Topic_Pattern, // Merged tree patterns on the tree root, fixed at compile.
	topic_tree:          ^Ws_App, // Tree root owning the topic registry; nil means this app.
	topic_seq_floor:     u64, // Highest seq given to an ended topic; guarded by topics_mu.
	topics:              map[string]^Ws_Topic_Info,
	room_evict_scan:     time.Tick, // Last forced empty-room scan; guarded by rooms_mu.
	room_evict_valid:    bool, // Whether room_evict_scan holds a scan time.
	codec_mu:            sync.Mutex,
	codec:               wc.Codec,
	codec_ready:         bool,
	comp_scratch:        [dynamic]u8,
	users:               ^Ws_User_Table, // Identified users of this app, made at the first identify.
	space_registry:      ^Ws_Space_Registry, // Spaces of this app tree, made at the first space route.
	deflated_conns:      int, // Atomic count of open deflated connections on this app.
	room_history_bytes:  u64, // Atomic total history text bytes of the rooms of this app.
	publish_refusals:    u64, // Atomic count of loop queue refusals during publish.
}

// ws_state returns the WebSocket state that belongs to from: the app, a handler connection
// or an HTTP handler context all name the same tree state, so one proc body serves all three.
// Fails: nil for a nil app, context or connection, or an app with no WebSocket state yet.
// Memory: the state belongs to the app; threads still use it only through the usual locked or
// atomic accessors of each caller. Thread: any thread reading a live app, connection or context.
// Use: state := ono.ws_state(from)
ws_state :: proc{ws_state_app, ws_state_ctx, ws_state_ws}

// ws_state_app is the app form of ws_state.
@(private)
ws_state_app :: proc(app: ^App($S)) -> ^Ws_App {
	root := app_root(app)
	if root == nil {
		return nil
	}
	return root._ws
}

// ws_state_ctx is the HTTP handler form of ws_state.
@(private)
ws_state_ctx :: proc(c: ^Ctx($S)) -> ^Ws_App {
	if c == nil {
		return nil
	}
	root := app_root(c._root)
	if root == nil {
		return nil
	}
	return root._ws
}

// ws_state_ws is the connection form of ws_state; a closing connection still names its state,
// so publishing from a close handler works. The state is valid while the handler runs.
@(private)
ws_state_ws :: proc(ws: ^Ws($S)) -> ^Ws_App {
	if ws == nil || ws._loop == nil {
		return nil
	}
	return ws._loop.app
}

// ws_app_ensure returns the state of root, making it on first use.
@(private)
ws_app_ensure :: proc(root: ^App($S)) -> ^Ws_App {
	if root == nil {
		return nil
	}
	if root._ws != nil {
		return root._ws
	}
	allocator := root.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	state, err := new(Ws_App, allocator)
	if err != nil || state == nil {
		app_note(root, "websocket", "state", "out of memory")
		return nil
	}
	state^ = Ws_App{allocator = allocator}
	state.all = make([dynamic]^Ws_App, 0, 0, allocator)
	state.active = make([dynamic]^Ws_Loop, 0, 0, allocator)
	state.loops = make([dynamic]^Ws_Loop, 0, 0, allocator)
	state.comp_scratch = make([dynamic]u8, 0, 0, allocator)
	state.rooms = make(map[string]^Ws_Room_Info, 0, allocator)
	state.topic_patterns = make([dynamic]^Ws_Topic_Pattern, 0, 0, allocator)
	state.topic_patterns_all = make([dynamic]^Ws_Topic_Pattern, 0, 0, allocator)
	state.topics = make(map[string]^Ws_Topic_Info, 0, allocator)
	root._ws = state
	return state
}

// ws_app_mark_own records a ws route of root itself.
@(private)
ws_app_mark_own :: proc(root: ^App($S), compress: bool) -> ^Ws_App {
	state := ws_app_ensure(root)
	if state == nil {
		return nil
	}
	state.own = true
	state.enabled = true
	state.own_compress = state.own_compress || compress
	state.compress = state.own_compress
	return state
}

// ws_compile records which apps of a mount tree have WebSocket routes. It runs at compile time.
@(private)
ws_compile :: proc(root: ^App($S)) -> bool {
	if root == nil {
		return true
	}
	needs := root._ws != nil && root._ws.own
	for &m in root.mounts {
		if m.ws_state == nil {
			continue
		}
		child := cast(^Ws_App)m.ws_state(m.sub_addr)
		if child != nil && (child.enabled || sync.atomic_load_explicit(&child.topic_patterns_n, .Relaxed) > 0) {
			needs = true
		}
	}
	if !needs {
		if root._ws != nil {
			root._ws.enabled = false
			clear(&root._ws.all)
			clear(&root._ws.topic_patterns_all)
			root._ws.topic_tree = root._ws
			sync.atomic_store_explicit(&root._ws.topic_patterns_n, 0, .Relaxed)
		}
		return true
	}
	state := ws_app_ensure(root)
	if state == nil {
		return false
	}
	state.enabled = true
	state.compress = state.own_compress
	clear(&state.all)
	if !ws_app_all_add(state, state) {
		app_note(root, "websocket", "state", "out of memory")
		return false
	}
	for &m in root.mounts {
		if m.ws_state == nil {
			continue
		}
		child := cast(^Ws_App)m.ws_state(m.sub_addr)
		if child == nil || (!child.enabled && sync.atomic_load_explicit(&child.topic_patterns_n, .Relaxed) == 0) {
			continue
		}
		state.compress = state.compress || child.compress
		if !ws_app_all_add(state, child) {
			app_note(root, "websocket", "mounts", "out of memory")
			return false
		}
		for nested in child.all {
			if !ws_app_all_add(state, nested) {
				app_note(root, "websocket", "mounts", "out of memory")
				return false
			}
		}
	}
	if !ws_topics_merge_patterns(root, state) {
		return false
	}
	return true
}

// ws_app_all_add appends app to state.all when it is not there yet.
@(private)
ws_app_all_add :: proc(state, app: ^Ws_App) -> bool {
	for known in state.all {
		if known == app {
			return true
		}
	}
	if _, err := append(&state.all, app); err != nil {
		return false
	}
	return true
}

// ws_app_compress_locked compresses data into the shared compressor scratch. The caller holds
// state.codec_mu. The returned slice belongs to state.comp_scratch.
@(private)
ws_app_compress_locked :: proc(state: ^Ws_App, data: []u8) -> ([]u8, bool) {
	if state == nil || len(data) == 0 {
		return nil, false
	}
	if !state.codec_ready {
		copts := wc.Options{
			permessage_deflate = true,
			deflate            = wc.Permessage_Deflate{server_no_context_takeover = true, client_no_context_takeover = true},
		}
		if err := wc.codec_init(&state.codec, .Server, copts, state.allocator); err != .None {
			return nil, false
		}
		state.codec_ready = true
	}
	if perr := wc.compress_payload(&state.codec, data, &state.comp_scratch); perr != .None {
		return nil, false
	}
	return state.comp_scratch[:], true
}

// ws_app_trim_comp_scratch_locked gives the scratch buffer back when it grew above 64 KiB.
// The caller holds state.codec_mu.
@(private)
ws_app_trim_comp_scratch_locked :: proc(state: ^Ws_App) {
	if state != nil && cap(state.comp_scratch) > WS_COMP_SCRATCH_KEEP_BYTES {
		delete(state.comp_scratch)
		state.comp_scratch = make([dynamic]u8, 0, 0, state.allocator)
	}
}

// ws_app_compressed_frame compresses data once with the shared publish compressor and builds the
// compressed server frame. The bytes belong to allocator. Only call it when deflated connections exist.
@(private)
ws_app_compressed_frame :: proc(state: ^Ws_App, kind: Ws_Kind, data: []u8, allocator: mem.Allocator) -> ([]u8, bool) {
	if state == nil || len(data) == 0 {
		return nil, false
	}
	sync.mutex_lock(&state.codec_mu)
	defer sync.mutex_unlock(&state.codec_mu)
	defer ws_app_trim_comp_scratch_locked(state)
	payload, ok := ws_app_compress_locked(state, data)
	if !ok {
		return nil, false
	}
	opcode := wc.Opcode.Text if kind == .Text else wc.Opcode.Binary
	hlen := wc.header_len_of(len(payload), false)
	frame, err := make([]u8, hlen + len(payload), allocator)
	if err != nil {
		return nil, false
	}
	hn, herr := wc.encode_message_header(frame, opcode, len(payload), true, true, {}, false)
	if herr != .None || hn != hlen {
		delete(frame, allocator)
		return nil, false
	}
	copy(frame[hlen:], payload)
	return frame, true
}

// ws_app_destroy frees the app-level WebSocket state, its rooms and the loop control blocks.
@(private)
ws_app_destroy :: proc(a: ^App($S)) {
	if a == nil || a._ws == nil {
		return
	}
	state := a._ws
	for l in state.loops {
		ws_loop_destroy(l)
	}
	delete(state.loops)
	ws_rooms_destroy(state)
	ws_topics_destroy(state)
	ws_users_destroy(state)
	ws_space_registry_destroy(state)
	if state.codec_ready {
		wc.codec_destroy(&state.codec)
		state.codec_ready = false
	}
	delete(state.comp_scratch)
	delete(state.all)
	delete(state.active)
	free(state, state.allocator)
	a._ws = nil
}
