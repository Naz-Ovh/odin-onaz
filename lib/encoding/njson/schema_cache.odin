// Optional caller-owned schema plan cache; one cache per thread, no globals or locks.
package njson

import "base:runtime"
import "core:mem"

Schema_Cache :: struct {
	allocator:      runtime.Allocator,
	marshal_head:   ^Schema_Marshal_Node,
	unmarshal_head: ^Schema_Unmarshal_Node,
}

@(private)
Schema_Plan_Key :: struct {
	tid:        typeid,
	flags:      u64,
	hooks_hash: u64,
}

@(private)
Schema_Marshal_Node :: struct {
	next:        ^Schema_Marshal_Node,
	key:         Schema_Plan_Key,
	plan:        Field_Plan,
	block_bytes: int,
}

@(private)
Schema_Unmarshal_Node :: struct {
	next:        ^Schema_Unmarshal_Node,
	key:         Schema_Plan_Key,
	plan:        Unmarshal_Field_Plan,
	block_bytes: int,
}

// schema_cache_init prepares cache to own schema plans allocated with allocator.
schema_cache_init :: proc(cache: ^Schema_Cache, allocator := context.allocator) {
	if cache == nil { return }
	cache^ = {}
	cache.allocator = allocator
	if cache.allocator.procedure == nil { cache.allocator = context.allocator }
}

// schema_cache_destroy frees every plan the cache owns and resets it to empty.
schema_cache_destroy :: proc(cache: ^Schema_Cache) {
	if cache == nil { return }
	alloc := cache.allocator
	if alloc.procedure != nil {
		node := cache.marshal_head
		for node != nil {
			next := node.next
			mem.free_with_size(rawptr(node), node.block_bytes, alloc)
			node = next
		}
		unode := cache.unmarshal_head
		for unode != nil {
			next := unode.next
			mem.free_with_size(rawptr(unode), unode.block_bytes, alloc)
			unode = next
		}
	}
	cache^ = {}
}

@(private, require_results) schema_hash_mix :: #force_inline proc(h, v: u64) -> u64 {
	return (h ~ v) * 1099511628211
}

@(private, require_results) schema_marshal_flags :: proc(opts: Marshal_Options) -> (flags, hooks_hash: u64) {
	if opts.escape_html { flags |= 1 << 0 }
	if opts.use_enum_names { flags |= 1 << 1 }
	if opts.sort_maps_by_key { flags |= 1 << 2 }
	if opts.omit_empty_all { flags |= 1 << 3 }
	if len(opts.custom_marshalers) > 0 {
		h := u64(1469598103934665603) ~ u64(len(opts.custom_marshalers))
		for e in opts.custom_marshalers {
			h = schema_hash_mix(h, transmute(u64)e.id)
			h = schema_hash_mix(h, u64(transmute(uintptr)e.fn))
		}
		hooks_hash = h
	}
	return flags, hooks_hash
}

@(private, require_results) schema_unmarshal_flags :: proc(opts: Unmarshal_Options) -> (flags, hooks_hash: u64) {
	flags = u64(opts.max_depth) | (u64(1) << 32 if opts.disallow_unknown_fields else 0)
	if len(opts.custom_unmarshalers) > 0 {
		h := u64(1469598103934665603) ~ u64(len(opts.custom_unmarshalers))
		for e in opts.custom_unmarshalers {
			h = schema_hash_mix(h, transmute(u64)e.id)
			h = schema_hash_mix(h, u64(transmute(uintptr)e.fn))
		}
		hooks_hash = h
	}
	return flags, hooks_hash
}

// schema_block_layout returns exact payload offsets after the node header.
@(private, require_results)
schema_block_layout :: proc(
	header_size, header_align: int,
	entry_size, entry_count, entry_align: int,
	key_bytes: int,
) -> (entries_off, key_off, total: int, ok: bool) {
	if header_size <= 0 || header_align <= 0 || entry_size <= 0 || entry_count < 0 || entry_align <= 0 || key_bytes < 0 {
		return 0, 0, 0, false
	}
	if entry_count > max(int) / entry_size { return 0, 0, 0, false }
	ent_bytes := entry_count * entry_size
	base := uintptr(header_size)
	aligned := (base + uintptr(entry_align) - 1) & ~(uintptr(entry_align) - 1)
	if aligned > uintptr(max(int)) { return 0, 0, 0, false }
	entries_off = int(aligned)
	if entries_off > max(int) - ent_bytes { return 0, 0, 0, false }
	key_off = entries_off + ent_bytes
	if key_bytes > max(int) - key_off { return 0, 0, 0, false }
	return entries_off, key_off, key_off + key_bytes, true
}

@(private, require_results)
schema_marshal_get :: proc(cache: ^Schema_Cache, key: Schema_Plan_Key) -> (Field_Plan, bool) {
	if cache == nil { return {}, false }
	for node := cache.marshal_head; node != nil; node = node.next {
		if node.key == key { return node.plan, true }
	}
	return {}, false
}

@(private)
schema_marshal_put :: proc(cache: ^Schema_Cache, key: Schema_Plan_Key, plan: Field_Plan) {
	if cache == nil || cache.allocator.procedure == nil { return }
	eoff, koff, total, ok := schema_block_layout(
		size_of(Schema_Marshal_Node), align_of(Schema_Marshal_Node),
		size_of(Field_Plan_Entry), len(plan.entries), align_of(Field_Plan_Entry),
		len(plan.key_buf),
	)
	if !ok { return }
	block_align := max(align_of(Schema_Marshal_Node), align_of(Field_Plan_Entry))
	buf, aerr := mem.alloc_bytes_non_zeroed(total, block_align, cache.allocator)
	if aerr != nil { return }
	base := raw_data(buf)
	entries: []Field_Plan_Entry
	if len(plan.entries) > 0 {
		ep := rawptr(uintptr(base) + uintptr(eoff))
		entries = ([^]Field_Plan_Entry)(ep)[:len(plan.entries)]
		mem.copy(raw_data(entries), raw_data(plan.entries), len(plan.entries) * size_of(Field_Plan_Entry))
	}
	key_buf: []u8
	if len(plan.key_buf) > 0 {
		kp := rawptr(uintptr(base) + uintptr(koff))
		key_buf = ([^]u8)(kp)[:len(plan.key_buf)]
		mem.copy(raw_data(key_buf), raw_data(plan.key_buf), len(plan.key_buf))
	}
	node := (^Schema_Marshal_Node)(base)
	node^ = Schema_Marshal_Node{
		next = cache.marshal_head,
		key = key,
		plan = Field_Plan{
			entries = entries,
			key_buf = key_buf,
			has_omit = plan.has_omit,
			all_short = plan.all_short,
		},
		block_bytes = total,
	}
	cache.marshal_head = node
}

@(private, require_results)
schema_unmarshal_get :: proc(cache: ^Schema_Cache, key: Schema_Plan_Key) -> (Unmarshal_Field_Plan, bool) {
	if cache == nil { return {}, false }
	for node := cache.unmarshal_head; node != nil; node = node.next {
		if node.key == key { return node.plan, true }
	}
	return {}, false
}

@(private)
schema_unmarshal_put :: proc(cache: ^Schema_Cache, key: Schema_Plan_Key, plan: Unmarshal_Field_Plan) {
	if cache == nil || cache.allocator.procedure == nil { return }
	eoff, koff, total, ok := schema_block_layout(
		size_of(Schema_Unmarshal_Node), align_of(Schema_Unmarshal_Node),
		size_of(Unmarshal_Field_Plan_Entry), len(plan.entries), align_of(Unmarshal_Field_Plan_Entry),
		len(plan.key_buf),
	)
	if !ok { return }
	block_align := max(align_of(Schema_Unmarshal_Node), align_of(Unmarshal_Field_Plan_Entry))
	buf, aerr := mem.alloc_bytes_non_zeroed(total, block_align, cache.allocator)
	if aerr != nil { return }
	base := raw_data(buf)
	entries: []Unmarshal_Field_Plan_Entry
	if len(plan.entries) > 0 {
		ep := rawptr(uintptr(base) + uintptr(eoff))
		entries = ([^]Unmarshal_Field_Plan_Entry)(ep)[:len(plan.entries)]
		mem.copy(raw_data(entries), raw_data(plan.entries), len(plan.entries) * size_of(Unmarshal_Field_Plan_Entry))
	}
	key_buf: []u8
	if len(plan.key_buf) > 0 {
		kp := rawptr(uintptr(base) + uintptr(koff))
		key_buf = ([^]u8)(kp)[:len(plan.key_buf)]
		mem.copy(raw_data(key_buf), raw_data(plan.key_buf), len(plan.key_buf))
		old_base := uintptr(raw_data(plan.key_buf))
		for i in 0 ..< len(entries) {
			q := entries[i].quoted
			if len(q) == 0 { continue }
			old_off := uintptr(raw_data(q)) - old_base
			if old_off > uintptr(len(key_buf)) || uintptr(len(q)) > uintptr(len(key_buf)) - old_off {
				mem.free_with_size(base, total, cache.allocator)
				return
			}
			entries[i].quoted = transmute(string)key_buf[int(old_off):int(old_off) + len(q)]
		}
	}
	node := (^Schema_Unmarshal_Node)(base)
	node^ = Schema_Unmarshal_Node{
		next = cache.unmarshal_head,
		key = key,
		plan = Unmarshal_Field_Plan{entries = entries, key_buf = key_buf},
		block_bytes = total,
	}
	cache.unmarshal_head = node
}
