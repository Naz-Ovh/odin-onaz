package sui_core

import "base:runtime"
import bcs "onaz:encoding/bcs"

// Basic Sui transaction BCS decoders and allocation-copy helpers.

@(private = "package", require_results)
copy_bytes_alloc :: proc(src: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(src) == 0 {
		return nil, .None
	}
	dst, aerr := make([]u8, len(src), allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	copy(dst, src)
	return dst, .None
}

@(private = "package", require_results)
copy_string_alloc :: proc(src: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(src) == 0 {
		return "", .None
	}
	buf, aerr := make([]u8, len(src), allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	copy(buf, transmute([]u8)src)
	return string(buf), .None
}

@(require_results)
address_decode :: proc(d: ^bcs.Decoder) -> (Address, Error) {
	raw: [32]u8
	if err := bcs.get_fixed(d, raw[:]); err != .None {
		return {}, map_bcs_error(err)
	}
	return address_from_bytes(raw), .None
}

@(require_results)
object_digest_decode :: proc(d: ^bcs.Decoder) -> (Object_Digest, Error) {
	raw, err := bcs.get_bytes(d)
	if err != .None {
		return {}, map_bcs_error(err)
	}
	if len(raw) != OBJECT_DIGEST_SIZE {
		return {}, .Invalid_Digest_Length
	}
	out: [32]u8
	copy(out[:], raw)
	return object_digest_from_bytes(out), .None
}

@(require_results)
object_ref_decode :: proc(d: ^bcs.Decoder) -> (Object_Ref, Error) {
	id, ierr := address_decode(d)
	if ierr != .None {
		return {}, ierr
	}
	version, verr := bcs.get_u64(d)
	if verr != .None {
		return {}, map_bcs_error(verr)
	}
	digest, derr := object_digest_decode(d)
	if derr != .None {
		return {}, derr
	}
	return Object_Ref{object_id = id, version = version, digest = digest}, .None
}

@(require_results)
shared_object_mutability_decode :: proc(d: ^bcs.Decoder) -> (Shared_Object_Mutability, Error) {
	tag, err := bcs.get_variant(d)
	if err != .None {
		return {}, map_bcs_error(err)
	}
	if tag > u32(Shared_Object_Mutability.Non_Exclusive_Write) {
		return {}, .Invalid_Transaction_Data
	}
	return Shared_Object_Mutability(tag), .None
}

@(require_results)
object_arg_decode :: proc(d: ^bcs.Decoder) -> (Object_Arg, Error) {
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	switch tag {
	case 0:
		ref, rerr := object_ref_decode(d)
		if rerr != .None {
			return {}, rerr
		}
		return Object_Arg_Imm_Or_Owned{reference = ref}, .None
	case 1:
		id, ierr := address_decode(d)
		if ierr != .None {
			return {}, ierr
		}
		version, verr := bcs.get_u64(d)
		if verr != .None {
			return {}, map_bcs_error(verr)
		}
		mut, merr := shared_object_mutability_decode(d)
		if merr != .None {
			return {}, merr
		}
		return Object_Arg_Shared{
			id = id,
			initial_shared_version = version,
			mutability = mut,
		}, .None
	case 2:
		ref, rerr := object_ref_decode(d)
		if rerr != .None {
			return {}, rerr
		}
		return Object_Arg_Receiving{reference = ref}, .None
	}
	return {}, .Invalid_Transaction_Data
}

@(require_results)
call_arg_decode :: proc(d: ^bcs.Decoder, allocator := context.allocator) -> (Call_Arg, Error) {
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	switch tag {
	case 0:
		raw, rerr := bcs.get_bytes(d)
		if rerr != .None {
			return {}, map_bcs_error(rerr)
		}
		bytes, berr := copy_bytes_alloc(raw, allocator)
		if berr != .None {
			return {}, berr
		}
		return Call_Arg_Pure{bytes = bytes}, .None
	case 1:
		obj, oerr := object_arg_decode(d)
		if oerr != .None {
			return {}, oerr
		}
		return Call_Arg_Object{object = obj}, .None
	}
	return {}, .Invalid_Transaction_Data
}

