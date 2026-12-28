package ono

import ws_server "onaz:net/ws/server"

// Ws_User_Node is one identified connection of a loop: it links the per-entry list of its loop and
// is reached from the by-connection table. Loop thread only; freed when the connection leaves.
@(private)
Ws_User_Node :: struct {
	entry: ^Ws_User_Entry,
	conn:  rawptr, // The Ws view of the connection; its key in the by-connection table.
	next:  ^Ws_User_Node,
	prev:  ^Ws_User_Node,
}

// Ws_Loop_Users is the per-loop user state, made at the first identify of the loop and freed when
// its last identified connection leaves. Both tables are touched only by the loop thread.
@(private)
Ws_Loop_Users :: struct {
	by_conn:  map[rawptr]^Ws_User_Node,
	by_entry: map[^Ws_User_Entry]^Ws_User_Node, // Head of the per-entry list of this loop.
	count:    int,
	walk:     ^Ws_User_Node, // Next node of a running delivery; an unlink moves it on.
}

// ws_user_loop_ensure returns the per-loop user state, making it at the first identify.
@(private, require_results)
ws_user_loop_ensure :: proc(l: ^Ws_Loop) -> ^Ws_Loop_Users {
	if l == nil {
		return nil
	}
	if l.users != nil {
		return l.users
	}
	users, uerr := new(Ws_Loop_Users, l.allocator)
	if uerr != nil || users == nil {
		return nil
	}
	users^ = Ws_Loop_Users{
		by_conn  = make(map[rawptr]^Ws_User_Node, 0, l.allocator),
		by_entry = make(map[^Ws_User_Entry]^Ws_User_Node, 0, l.allocator),
	}
	l.users = users
	return users
}

// ws_user_loop_drop_empty frees the per-loop user state once its last identified connection left.
@(private)
ws_user_loop_drop_empty :: proc(l: ^Ws_Loop) {
	if l == nil || l.users == nil || l.users.count > 0 {
		return
	}
	delete(l.users.by_conn)
	delete(l.users.by_entry)
	free(l.users, l.allocator)
	l.users = nil
}

// ws_user_loop_node returns the identified node of one connection on its loop, or nil.
@(private)
ws_user_loop_node :: proc(l: ^Ws_Loop, conn: rawptr) -> ^Ws_User_Node {
	if l == nil || l.users == nil || conn == nil {
		return nil
	}
	return l.users.by_conn[conn]
}

// ws_user_entry_list_unlink takes node out of the list of its entry on this loop. Loop thread only.
@(private)
ws_user_entry_list_unlink :: proc(l: ^Ws_Loop, node: ^Ws_User_Node) {
	if l == nil || l.users == nil || node == nil || node.entry == nil {
		return
	}
	if l.users.walk == node {
		l.users.walk = node.next
	}
	if node.prev != nil {
		node.prev.next = node.next
	} else if l.users.by_entry[node.entry] == node {
		if node.next != nil {
			l.users.by_entry[node.entry] = node.next
		} else {
			delete_key(&l.users.by_entry, node.entry)
		}
	}
	if node.next != nil {
		node.next.prev = node.prev
	}
	node.next = nil
	node.prev = nil
}

// ws_user_entry_list_link pushes node at the head of the list of its entry on this loop.
@(private, require_results)
ws_user_entry_list_link :: proc(l: ^Ws_Loop, node: ^Ws_User_Node) -> bool {
	if l == nil || l.users == nil || node == nil || node.entry == nil {
		return false
	}
	head := l.users.by_entry[node.entry]
	node.next = head
	node.prev = nil
	if head != nil {
		head.prev = node
	}
	l.users.by_entry[node.entry] = node
	return l.users.by_entry[node.entry] == node
}

// ws_user_loop_add registers a fresh identified connection on its loop, allocating its node. The
// caller already raised the app count and lowers it again when this returns false.
@(private, require_results)
ws_user_loop_add :: proc(l: ^Ws_Loop, conn: rawptr, entry: ^Ws_User_Entry) -> bool {
	if l == nil || conn == nil || entry == nil {
		return false
	}
	node, nerr := new(Ws_User_Node, l.allocator)
	if nerr != nil || node == nil {
		return false
	}
	node^ = Ws_User_Node{entry = entry, conn = conn}
	users := ws_user_loop_ensure(l)
	if users == nil {
		free(node, l.allocator)
		return false
	}
	users.by_conn[conn] = node
	if users.by_conn[conn] != node {
		free(node, l.allocator)
		ws_user_loop_drop_empty(l)
		return false
	}
	if !ws_user_entry_list_link(l, node) {
		delete_key(&users.by_conn, conn)
		free(node, l.allocator)
		ws_user_loop_drop_empty(l)
		return false
	}
	users.count += 1
	return true
}

// ws_user_loop_move retargets one identified connection to another entry. It allocates nothing
// beyond the list table insert, and on failure it puts the node back on its old entry, so the
// caller can lower the new app count and keep the old identity.
@(private, require_results)
ws_user_loop_move :: proc(l: ^Ws_Loop, node: ^Ws_User_Node, entry: ^Ws_User_Entry) -> bool {
	if l == nil || node == nil || entry == nil {
		return false
	}
	if node.entry == entry {
		return true
	}
	old_entry := node.entry
	ws_user_entry_list_unlink(l, node)
	node.entry = entry
	if ws_user_entry_list_link(l, node) {
		return true
	}
	node.entry = old_entry
	_ = ws_user_entry_list_link(l, node)
	return false
}

// ws_user_identify identifies ws as user_id on its loop, replacing a previous id.
// Fails: false for an invalid id, a closed connection, a refused limit or out of memory.
// A failed identify keeps the previous identity unchanged.
// Thread: loop thread, in open, a handler or drain. See: ws_user_current, ws_user_count
ws_user_identify :: proc(ws: ^Ws($S), user_id: string, limit: int) -> bool {
	if ws == nil || ws._closed || ws._conn == nil || ws._loop == nil || ws._loop.app == nil ||
		!ws_user_valid_id(user_id) || limit < 0 {
		return false
	}
	view := cast(^Ws(u8))rawptr(ws)
	l := ws._loop
	node := ws_user_loop_node(l, rawptr(view))
	if node != nil && node.entry != nil && node.entry.key == user_id {
		return true
	}
	entry, ok := ws_user_app_incr(l.app, user_id, l, limit)
	if !ok {
		return false
	}
	if node != nil {
		old_entry := node.entry
		if !ws_user_loop_move(l, node, entry) {
			ws_user_app_decr(entry, l)
			return false
		}
		ws_user_app_decr(old_entry, l)
		ws_presence_conn_identified(view, l, user_id)
		return true
	}
	if !ws_user_loop_add(l, rawptr(view), entry) {
		ws_user_app_decr(entry, l)
		return false
	}
	ws_presence_conn_identified(view, l, user_id)
	return true
}

// ws_user_current returns the user id ws identified as, or "" when it never identified.
// Memory: valid until the connection closes or identifies again.
// Thread: loop thread. See: ws_user_identify
ws_user_current :: proc(ws: ^Ws($S)) -> string {
	if ws == nil || ws._loop == nil {
		return ""
	}
	node := ws_user_loop_node(ws._loop, rawptr(cast(^Ws(u8))rawptr(ws)))
	if node == nil || node.entry == nil {
		return ""
	}
	return node.entry.key
}

// ws_users_conn_closed removes the identification of a closing connection, if it has one, and
// lowers the app count of its user. Loop thread only.
@(private)
ws_users_conn_closed :: proc(ws: ^Ws($S)) {
	if ws == nil || ws._loop == nil || ws._loop.users == nil {
		return
	}
	l := ws._loop
	users := l.users
	node := ws_user_loop_node(l, rawptr(cast(^Ws(u8))rawptr(ws)))
	if node == nil {
		return
	}
	entry := node.entry
	conn := node.conn
	ws_user_entry_list_unlink(l, node)
	delete_key(&users.by_conn, conn)
	if users.count > 0 {
		users.count -= 1
	}
	free(node, l.allocator)
	ws_user_app_decr(entry, l)
	ws_user_loop_drop_empty(l)
}

// ws_user_loop_reset drops every identified connection a stopped loop still held, lowering each
// app count, so stop with identified users leaves the table at zero.
@(private)
ws_user_loop_reset :: proc(l: ^Ws_Loop) {
	if l == nil || l.users == nil {
		return
	}
	users := l.users
	l.users = nil
	for _, node in users.by_conn {
		entry := node.entry
		free(node, l.allocator)
		ws_user_app_decr(entry, l)
	}
	delete(users.by_conn)
	delete(users.by_entry)
	free(users, l.allocator)
}

// ws_user_try_send sends one shared frame to one connection under the direct-message rule: the
// socket backpressure of the connection decides, dropping this message when it waits too long.
@(private)
ws_user_try_send :: proc(c: ^ws_server.Conn, frame: ^Ws_Frame_Data) {
	if c == nil || frame == nil || len(frame.plain) < 2 {
		return
	}
	ws_server.conn_drain_queued(c)
	if c.cleaned || c.state != .Open {
		return
	}
	chosen := frame.plain
	if c.deflate_on && len(frame.compressed) > 0 {
		chosen = frame.compressed
	}
	_, _ = ws_server.send_frame(c, chosen)
}

// ws_user_walk_next returns the current node of a running delivery and steps past it. A callback may
// close or move any connection between two steps, also the last one, which frees the loop state.
@(private)
ws_user_walk_next :: proc(l: ^Ws_Loop) -> ^Ws_User_Node {
	if l.users == nil || l.users.walk == nil {
		return nil
	}
	node := l.users.walk
	l.users.walk = node.next
	return node
}

// ws_user_pub_run delivers one user publication on one loop to each connection of its user there.
@(private)
ws_user_pub_run :: proc(l: ^Ws_Loop, pub: ^Ws_User_Pub) {
	if l == nil || l.users == nil || pub == nil || pub.entry == nil || pub.frame == nil {
		return
	}
	l.users.walk = l.users.by_entry[pub.entry]
	for node := ws_user_walk_next(l); node != nil; node = ws_user_walk_next(l) {
		view := cast(^Ws(u8))node.conn
		if view != nil && !view._closed && view._conn != nil {
			ws_user_try_send(view._conn, pub.frame)
		}
	}
}
