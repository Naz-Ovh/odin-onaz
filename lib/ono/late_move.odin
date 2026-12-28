package ono

import ono_request "onaz:ono/request"
import "base:runtime"
import "core:mem"
import "core:sync"
import jwt "onaz:crypto/jwt"
import "onaz:net/http/parse"
import "onaz:net/http/server"

#assert(size_of(Ctx(Empty)) == size_of(Ctx(int)))
#assert(align_of(Ctx(Empty)) == align_of(Ctx(int)))

// Reloc maps a text that points into the old head buffer to the copied head buffer.
Reloc :: ono_request.Reloc

// Head_Range collects the smallest address range that holds every request head text.
@(private)
Head_Range :: struct {
	lo, hi: uintptr,
	ok:     bool,
}

// head_range_add widens the range to include s.
@(private)
head_range_add :: proc(r: ^Head_Range, s: string) {
	if len(s) == 0 {
		return
	}
	p := uintptr(raw_data(s))
	q := p + uintptr(len(s))
	if !r.ok {
		r.lo, r.hi, r.ok = p, q, true
		return
	}
	if p < r.lo {
		r.lo = p
	}
	if q > r.hi {
		r.hi = q
	}
}

// relocate_string moves a string that lies inside the old head range into the copy.
relocate_string :: ono_request.relocate_string

// relocate_bytes moves a byte slice that starts inside the old head range.
@(private)
relocate_bytes :: proc(s: ^[]u8, rel: Reloc) {
	if !rel.active || len(s^) == 0 {
		return
	}
	p := uintptr(raw_data(s^))
	n := uintptr(len(s^))
	if p < rel.lo || p >= rel.hi || n > rel.hi - p {
		return
	}
	q := rel.new_base + (p - rel.lo)
	s^ = ([^]u8)(q)[:len(s^)]
}

// relocate_type walks a value by its runtime type and moves strings and slices into the head copy.
@(private)
relocate_type :: proc(ti: ^runtime.Type_Info, data: rawptr, rel: Reloc) {
	if !rel.active || ti == nil || data == nil {
		return
	}
	switch v in ti.variant {
	case ^runtime.Type_Info_Named:
		relocate_type(v.base, data, rel)
	case ^runtime.Type_Info_String:
		if !v.is_cstring {
			relocate_string(cast(^string)data, rel)
		}
	case ^runtime.Type_Info_Slice:
		raw := cast(^runtime.Raw_Slice)data
		if raw.len > 0 && raw.data != nil {
			p := uintptr(raw.data)
			n := uintptr(raw.len) * uintptr(v.elem_size)
			if p >= rel.lo && p < rel.hi && n <= rel.hi - p {
				raw.data = rawptr(rel.new_base + (p - rel.lo))
			}
		}
	case ^runtime.Type_Info_Array:
		for i in 0 ..< v.count {
			relocate_type(v.elem, rawptr(uintptr(data) + uintptr(i * v.elem_size)), rel)
		}
	case ^runtime.Type_Info_Enumerated_Array:
		if !v.is_sparse {
			for i in 0 ..< v.count {
				relocate_type(v.elem, rawptr(uintptr(data) + uintptr(i * v.elem_size)), rel)
			}
		}
	case ^runtime.Type_Info_Struct:
		for i in 0 ..< int(v.field_count) {
			relocate_type(v.types[i], rawptr(uintptr(data) + v.offsets[i]), rel)
		}
	case ^runtime.Type_Info_Pointer, ^runtime.Type_Info_Multi_Pointer,
	     ^runtime.Type_Info_Dynamic_Array, ^runtime.Type_Info_Map,
	     ^runtime.Type_Info_Procedure, ^runtime.Type_Info_Integer,
	     ^runtime.Type_Info_Rune, ^runtime.Type_Info_Float,
	     ^runtime.Type_Info_Complex, ^runtime.Type_Info_Quaternion,
	     ^runtime.Type_Info_Boolean, ^runtime.Type_Info_Any,
	     ^runtime.Type_Info_Type_Id, ^runtime.Type_Info_Enum,
	     ^runtime.Type_Info_Bit_Set, ^runtime.Type_Info_Bit_Field,
	     ^runtime.Type_Info_Parameters, ^runtime.Type_Info_Simd_Vector,
	     ^runtime.Type_Info_Matrix, ^runtime.Type_Info_Soa_Pointer,
	     ^runtime.Type_Info_Fixed_Capacity_Dynamic_Array, ^runtime.Type_Info_Union:
	}
}

// relocate_value walks the value of node data by its typeid.
@(private)
relocate_value :: proc(data: rawptr, id: typeid, rel: Reloc) {
	if data == nil || !rel.active {
		return
	}
	relocate_type(type_info_of(id), data, rel)
}

// late_relocate_headers moves the strings of a response header array that are active.
@(private)
late_relocate_resp_headers :: proc(r: ^Request, rel: Reloc) {
	if len(r._more_headers) > 0 {
		n := min(r.resp_hdr_len, len(r._more_headers))
		for i in 0 ..< n {
			relocate_string(&r._more_headers[i].name, rel)
			relocate_string(&r._more_headers[i].value, rel)
		}
		return
	}
	n := min(r.resp_hdr_len, INLINE_RESP_HEADERS)
	for i in 0 ..< n {
		relocate_string(&r.resp_headers[i].name, rel)
		relocate_string(&r.resp_headers[i].value, rel)
	}
}

// late_relocate_form moves texts of a parsed form that point into the head.
@(private)
late_relocate_form :: proc(s: ^Form_State, rel: Reloc) {
	if s == nil {
		return
	}
	for &p in s.pairs {
		relocate_string(&p.key, rel)
		relocate_string(&p.value, rel)
	}
	for &entry in s.files {
		relocate_string(&entry.field, rel)
		relocate_string(&entry.file.name, rel)
		relocate_string(&entry.file.content_type, rel)
		relocate_bytes(&entry.file.data, rel)
	}
}

// late_relocate_ctx moves every text in a moved context that points into the old head buffer.
@(private)
late_relocate_ctx :: proc(c: ^Ctx(Empty), rel: Reloc) {
	if !rel.active {
		return
	}
	r := &c.request
	relocate_string(&r.method, rel)
	relocate_string(&r.path, rel)
	relocate_string(&r.query, rel)
	for &h in r.req_headers {
		relocate_string(&h.name, rel)
		relocate_string(&h.value, rel)
	}
	nparam := min(r.param_count, MAX_PARAMS)
	for i in 0 ..< nparam {
		relocate_string(&r.params[i].key, rel)
		relocate_string(&r.params[i].value, rel)
	}
	late_relocate_resp_headers(r, rel)
	relocate_string(&r._full_path, rel)
	relocate_string(&r._allow, rel)
	relocate_string(&r._request_id, rel)
	late_relocate_form(r._form, rel)
	for node := r._values; node != nil; node = node.next {
		relocate_value(node.data, node.id, rel)
	}
	for node := r._hooks; node != nil; node = node.next {
		if node.move != nil {
			node.move(node, rel.lo, rel.hi, rel.new_base)
		}
	}
	relocate_value(&c.jwt_claims, typeid_of(jwt.Claims), rel)
	relocate_value(&c.jwt_header, typeid_of(jwt.Header), rel)
	relocate_bytes(&c.jwt_payload, rel)
}

// head_copy_and_relocate copies the request head and headers into the current arena of c and
// moves every text of the context that pointed into the old head buffer. Late answers and
// WebSocket connections that keep middleware state use it.
@(private)
head_copy_and_relocate :: proc(c: ^Ctx($S)) -> (rel: Reloc, ok: bool) {
	hr: Head_Range
	head_range_add(&hr, c.method)
	head_range_add(&hr, c.path)
	head_range_add(&hr, c.query)
	for h in c.req_headers {
		head_range_add(&hr, h.name)
		head_range_add(&hr, h.value)
	}
	if len(c.req_headers) > 0 {
		copied, err := make([]parse.Header, len(c.req_headers), c.arena)
		if err != nil {
			return {}, false
		}
		copy(copied, c.req_headers)
		c.req_headers = copied
	}
	if hr.ok && hr.hi > hr.lo {
		size := int(hr.hi - hr.lo)
		buf, err := make([]u8, size, c.arena)
		if err != nil {
			return {}, false
		}
		copy(buf, ([^]u8)(hr.lo)[:size])
		rel = Reloc{
			active   = uintptr(raw_data(buf)) != hr.lo,
			lo       = hr.lo,
			hi       = hr.hi,
			new_base = uintptr(raw_data(buf)),
		}
	}
	if len(c._allow) > 0 {
		allow := c._allow
		buf, err := make([]u8, len(allow), c.arena)
		if err != nil {
			return {}, false
		}
		copy(buf, transmute([]u8)allow)
		c._allow = string(buf)
	}
	late_relocate_ctx(cast(^Ctx(Empty))c, rel)
	return rel, true
}

// late_copy_head copies the head and headers into the request arena at defer_reply, so every
// text read from the context after that stays valid until the request ends.
@(private)
late_copy_head :: proc(c: ^Ctx($S), slot: ^Late_Slot) -> bool {
	rel, ok := head_copy_and_relocate(c)
	if !ok {
		return false
	}
	slot.reloc = rel
	return true
}

// late_save_inner keeps the typed context of a mounted app that deferred its answer. A landed
// slot is still in use as the outer context, so its copy waits for late_apply_inner.
@(private, require_results)
late_save_inner :: proc(slot_raw: rawptr, inner: rawptr) -> bool {
	if slot_raw == nil || inner == nil {
		return true
	}
	slot := cast(^Late_Slot)slot_raw
	if slot.landed {
		if slot.inner_ctx != nil {
			return true
		}
		saved, err := new(Ctx(Empty), slot.arena_alloc)
		if err != nil {
			return false
		}
		mem.copy(saved, inner, size_of(Ctx(Empty)))
		slot.inner_ctx = saved
		return true
	}
	if slot.ctx_saved {
		return true
	}
	mem.copy(&slot.ctx, inner, size_of(Ctx(Empty)))
	slot.ctx_saved = true
	return true
}

// late_apply_inner makes the mounted context that deferred during a late callback the context
// of the slot. The callback has returned, so nothing uses the outer context any more.
@(private)
late_apply_inner :: proc(slot: ^Late_Slot, c: ^Ctx($S)) {
	inner := slot.inner_ctx
	slot.inner_ctx = nil
	if slot.outer_info == nil {
		late_outer_set(slot, c, c._root)
	}
	request := c.request
	mem.copy(&slot.ctx, inner, size_of(Ctx(Empty)))
	path, whole, env := slot.ctx.path, slot.ctx._full_path, slot.ctx.request._env
	slot.ctx.request = request
	slot.ctx.path, slot.ctx._full_path, slot.ctx.request._env = path, whole, env
}

// late_outer_set keeps what the error handler of the outer app needs for a mounted answer.
@(private)
late_outer_set :: proc(slot: ^Late_Slot, c: ^Ctx($S), root: ^App(S)) {
	info, err := new(Late_Outer_Info, slot.arena_alloc)
	if err != nil {
		return
	}
	info^ = Late_Outer_Info{
		app       = rawptr(c.app),
		root      = rawptr(root),
		env       = rawptr(c._env),
		prefix    = c._url_prefix,
		path      = c.request.path,
		full_path = c.request._full_path,
	}
	slot.outer_info = info
	slot.outer_error = proc(slot: ^Late_Slot, err: Http_Error) -> Res {
		info2 := slot.outer_info
		if info2 == nil {
			return err
		}
		root2 := cast(^App(S))info2.root
		if root2 == nil || root2.error_handler == nil {
			return err
		}
		tmp: Ctx(S)
		mem.copy(&tmp, &slot.ctx, size_of(tmp))
		tmp.request = slot.ctx.request
		tmp.path = info2.path
		tmp._full_path = info2.full_path
		tmp._url_prefix = info2.prefix
		tmp.app = cast(^S)info2.app
		tmp._root = root2
		tmp._env = cast(^Request_Env)info2.env
		res := root2.error_handler(&tmp, err)
		slot.ctx.request = tmp.request
		slot.ctx.jwt_claims = tmp.jwt_claims
		slot.ctx.jwt_header = tmp.jwt_header
		slot.ctx.jwt_payload = tmp.jwt_payload
		slot.ctx.jwt_verified = tmp.jwt_verified
		return res
	}
}

// late_move moves a deferred request into its slot: head, arena and context. The chain has
// returned, so no stack frame of next still holds a pointer into this context.
@(private)
late_move :: proc(w: ^Loop_Worker($S), c: ^Ctx(S), req: ^server.Request, pending: ^Pending_Req) -> bool {
	if w == nil || c == nil {
		return false
	}
	ll: ^Late_Loop
	if c._loops != nil {
		ll = (cast(^Late_Loop)c._loops.late_loop)
	}
	if ll == nil {
		ll = w.late_loop
	}
	if ll == nil || ll.current_slot == nil {
		return false
	}
	sync.mutex_lock(&ll.mu)
	locked := true
	defer if locked {
		sync.mutex_unlock(&ll.mu)
	}
	slot := cast(^Late_Slot)ll.current_slot
	if slot.ctrl != ll || slot.landed ||
	   (slot.state != .Waiting && slot.state != .Posted) {
		return false
	}
	fresh, fresh_ok := late_arena_take(ll)
	if !fresh_ok {
		return false
	}
	if pending != nil {
		tmp_b := slot.body
		slot.body = pending.body
		pending.body = tmp_b
		if pending.body.allocator.procedure == nil {
			pending.body, _ = make([dynamic]u8, 0, SLOT_BODY_BYTES, w.allocator)
		}
	}
	old_box := w.arena
	old_alloc := w.arena_alloc
	slot.arena_box = old_box
	slot.arena_alloc = old_alloc
	w.arena = fresh
	w.arena_alloc = req_arena_allocator(&fresh.arena)
	late_relocate_ctx(cast(^Ctx(Empty))c, slot.reloc)
	sc := &slot.ctx
	if slot.ctx_saved {
		root := c._root
		if root == nil {
			root = w.app
		}
		late_outer_set(slot, c, root)
		saved_path := sc.request.path
		saved_full := sc.request._full_path
		saved_env := sc.request._env
		sc.request = c.request
		sc.request.path = saved_path
		sc.request._full_path = saved_full
		sc.request._env = saved_env
	} else {
		(cast(^Ctx(S))&slot.ctx)^ = c^
	}
	sc.request._late_slot = rawptr(slot)
	sc.request.arena = slot.arena_alloc
	sc.arena = slot.arena_alloc
	slot.raw_req = req
	slot.landed = true
	req.user_data = rawptr(slot)
	ll.current_slot = nil
	if slot.kind == .Blocking {
		slot.state = .Running
	}
	sync.mutex_unlock(&ll.mu)
	locked = false
	if slot.kind == .Blocking {
		detached_launch(slot, w.app)
	}
	return true
}
