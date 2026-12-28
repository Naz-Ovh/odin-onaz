package ono

import "core:mem"
import njson "onaz:encoding/njson"

// JSON_CACHE_SHARDS is how many njson schema caches one loop keeps. A call picks its shard by
// typeid, so many types do not walk one long plan list. Measured: one list at 300 types is
// slower than no cache; 16 shards stay faster than no cache at 1, 30 and 300 types.
@(private)
JSON_CACHE_SHARDS :: 16

// Json_Loop holds the njson field plans of one server loop.
// Fails: a plan allocation that fails leaves that type uncached; the call still works.
// Memory: plans live in allocator, never in a request arena. Nothing is allocated before the
// first JSON call of the loop. Destroyed when the loop ends.
// Thread: loop thread only. A nil Json_Loop means no cache.
@(private)
Json_Loop :: struct {
	allocator: mem.Allocator,
	caches:    [JSON_CACHE_SHARDS]njson.Schema_Cache,
	ready:     bool,
}

// json_loop_destroy frees every plan of set and marks it not ready. It allocates nothing.
@(private)
json_loop_destroy :: proc(set: ^Json_Loop) {
	if set == nil || !set.ready {
		return
	}
	for i in 0 ..< JSON_CACHE_SHARDS {
		njson.schema_cache_destroy(&set.caches[i])
	}
	set.ready = false
}

// json_loop_cache returns the shard cache for tid, making the shards on first use, or nil for a
// nil set. Thread: loop thread only.
@(private)
json_loop_cache :: proc(set: ^Json_Loop, tid: typeid) -> ^njson.Schema_Cache {
	if set == nil {
		return nil
	}
	if !set.ready {
		for i in 0 ..< JSON_CACHE_SHARDS {
			njson.schema_cache_init(&set.caches[i], set.allocator)
		}
		set.ready = true
	}
	#assert(JSON_CACHE_SHARDS == 1 << 4) // The shift below keeps 4 bits.
	h := transmute(u64)tid
	return &set.caches[int(((h ~ (h >> 32)) * 0x9e3779b97f4a7c15) >> 60)]
}

// json_marshal_opts returns the default marshal options with the loop cache of c for tid, when
// c has one. Without a loop the options carry no cache, as before.
@(private)
json_marshal_opts :: proc(c: ^Ctx($S), tid: typeid) -> njson.Marshal_Options {
	opts := njson.MARSHAL_DEFAULT
	if c != nil && c._loops != nil {
		opts.cache = json_loop_cache(cast(^Json_Loop)c._loops.json_loop, tid)
	}
	return opts
}

// json_unmarshal_opts returns the default unmarshal options with the loop cache of c for tid,
// when c has one. Without a loop the options carry no cache, as before.
@(private)
json_unmarshal_opts :: proc(c: ^Ctx($S), tid: typeid) -> njson.Unmarshal_Options {
	opts := njson.UNMARSHAL_DEFAULT
	if c != nil && c._loops != nil {
		opts.cache = json_loop_cache(cast(^Json_Loop)c._loops.json_loop, tid)
	}
	return opts
}
