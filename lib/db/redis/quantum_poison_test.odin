package redis

import "base:runtime"
import "core:mem"
import "core:testing"
import tls "onaz:crypto/tls"

@(private)
Poison_Block :: struct {
	ptr:   rawptr,
	size:  int,
	freed: bool,
}

@(private)
Poison_Alloc :: struct {
	backing: runtime.Allocator,
	blocks:  [dynamic]Poison_Block,
	bad:     int,
}

@(private)
poison_init :: proc(pa: ^Poison_Alloc, backing := context.allocator) {
	pa.backing = backing
	pa.blocks = make([dynamic]Poison_Block, 0, 16, context.allocator)
	pa.bad = 0
}

@(private)
poison_find :: proc(pa: ^Poison_Alloc, ptr: rawptr) -> int {
	for blk, i in pa.blocks {
		if blk.ptr == ptr && !blk.freed {
			return i
		}
	}
	return -1
}

@(private)
poison_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	pa := cast(^Poison_Alloc)data
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		res, err := pa.backing.procedure(pa.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err != nil {
			return res, err
		}
		if raw_data(res) != nil {
			append(&pa.blocks, Poison_Block{ptr = raw_data(res), size = size})
		}
		return res, nil
	case .Free:
		if old_memory == nil {
			return nil, nil
		}
		idx := poison_find(pa, old_memory)
		if idx < 0 {
			pa.bad += 1
			return nil, nil
		}
		blk := &pa.blocks[idx]
		mem.set(blk.ptr, 0xDD, blk.size)
		blk.freed = true
		return nil, nil
	case .Resize, .Resize_Non_Zeroed:
		if old_memory == nil {
			alloc_mode := mem.Allocator_Mode.Alloc if mode == .Resize else .Alloc_Non_Zeroed
			res, err := pa.backing.procedure(pa.backing.data, alloc_mode, size, alignment, nil, 0, loc)
			if err != nil {
				return res, err
			}
			if raw_data(res) != nil {
				append(&pa.blocks, Poison_Block{ptr = raw_data(res), size = size})
			}
			return res, nil
		}
		idx := poison_find(pa, old_memory)
		if idx < 0 {
			pa.bad += 1
			return nil, .Invalid_Pointer
		}
		if size == 0 {
			blk := &pa.blocks[idx]
			mem.set(blk.ptr, 0xDD, blk.size)
			blk.freed = true
			return nil, nil
		}
		alloc_mode := mem.Allocator_Mode.Alloc if mode == .Resize else .Alloc_Non_Zeroed
		res, err := pa.backing.procedure(pa.backing.data, alloc_mode, size, alignment, nil, 0, loc)
		if err != nil {
			return res, err
		}
		blk := &pa.blocks[idx]
		take := min(blk.size, size)
		copy(([^]u8)(raw_data(res))[:take], ([^]u8)(blk.ptr)[:take])
		mem.set(blk.ptr, 0xDD, blk.size)
		blk.freed = true
		append(&pa.blocks, Poison_Block{ptr = raw_data(res), size = size})
		return res, nil
	case .Free_All:
		for &blk in pa.blocks {
			if !blk.freed {
				mem.set(blk.ptr, 0xDD, blk.size)
				blk.freed = true
			}
		}
		return nil, nil
	case .Query_Features, .Query_Info:
		return pa.backing.procedure(pa.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, nil
}

@(private)
poison_check :: proc(t: ^testing.T, pa: ^Poison_Alloc, label: string) {
	bad_bytes := 0
	bad_blocks := 0
	freed_blocks := 0
	state_freed := 0
	for blk in pa.blocks {
		if !blk.freed {
			continue
		}
		freed_blocks += 1
		if blk.size == size_of(tls.X25519MLKEM768_State) {
			state_freed += 1
		}
		written := 0
		for v in ([^]u8)(blk.ptr)[:blk.size] {
			if v != 0xDD {
				written += 1
			}
		}
		if written > 0 {
			bad_blocks += 1
			bad_bytes += written
		}
	}
	for blk in pa.blocks {
		_, _ = pa.backing.procedure(pa.backing.data, .Free, 0, 0, blk.ptr, blk.size)
	}
	delete(pa.blocks)
	testing.expectf(t, pa.bad == 0, "%s: %d bad frees", label, pa.bad)
	testing.expectf(t, freed_blocks > 0, "%s: no freed blocks observed", label)
	testing.expectf(t, state_freed > 0, "%s: hybrid state block was not freed", label)
	testing.expectf(t, bad_bytes == 0, "%s: %d bytes written after free in %d blocks", label, bad_bytes, bad_blocks)
}
