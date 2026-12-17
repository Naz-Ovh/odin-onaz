#+build !freestanding
#+build !js
// OS file and process-environment integration for .env documents.
package dotenv

import "base:runtime"
import "core:os"

@(private)
Env_Context :: struct {
	allocator: runtime.Allocator,
	values:    [dynamic]string,
}

@(private)
process_env_lookup :: proc(user_data: rawptr, key: string) -> (value: string, ok: bool) {
	ctx := cast(^Env_Context)user_data
	v, found := os.lookup_env(key, ctx.allocator)
	if !found {
		return "", false
	}
	if _, aerr := append(&ctx.values, v); aerr != nil {
		delete(v, ctx.allocator)
		return "", false
	}
	return v, true
}

@(private)
env_context_destroy :: proc(ctx: ^Env_Context) {
	for v in ctx.values {
		delete(v, ctx.allocator)
	}
	delete(ctx.values)
}

// parse_file reads and parses one .env file, optionally expanding from the process environment.
@(require_results)
parse_file :: proc(
	path: string,
	opts := DEFAULT_OPTIONS,
	use_process_env := true,
	allocator := context.allocator,
) -> (doc: Document, err: Parse_Error) {
	data, rerr := os.read_entire_file_from_path(path, allocator)
	if rerr != nil {
		return Document{}, Parse_Error{
			kind    = .Io_Error,
			line    = 1,
			column  = 1,
			message = "failed to read dotenv file",
		}
	}
	defer delete(data, allocator)
	if !use_process_env {
		return parse_bytes(data, opts, nil, nil, allocator)
	}
	ctx := Env_Context{
		allocator = allocator,
		values    = make([dynamic]string, 0, 8, allocator),
	}
	defer env_context_destroy(&ctx)
	return parse_bytes(data, opts, process_env_lookup, rawptr(&ctx), allocator)
}

// parse_files layers several .env files in order, optionally skipping missing paths.
@(require_results)
parse_files :: proc(
	paths: []string,
	opts := DEFAULT_OPTIONS,
	ignore_missing := false,
	use_process_env := true,
	allocator := context.allocator,
) -> (doc: Document, err: Parse_Error) {
	document_init(&doc, allocator)
	ctx := Env_Context{
		allocator = allocator,
		values    = make([dynamic]string, 0, 8, allocator),
	}
	defer env_context_destroy(&ctx)
	fallback: Lookup_Proc = nil
	fallback_data: rawptr = nil
	if use_process_env {
		fallback = process_env_lookup
		fallback_data = rawptr(&ctx)
	}
	for path in paths {
		data, rerr := os.read_entire_file_from_path(path, allocator)
		if rerr != nil {
			if ignore_missing && rerr == os.General_Error.Not_Exist {
				continue
			}
			return doc, Parse_Error{
				kind    = .Io_Error,
				line    = 1,
				column  = 1,
				message = "failed to read dotenv file",
			}
		}
		perr := parse_into(&doc, string(data), opts, fallback, fallback_data)
		delete(data, allocator)
		if perr.kind != .None {
			return doc, perr
		}
	}
	return doc, {}
}

// apply_to_env writes document entries into the process environment.
@(require_results)
apply_to_env :: proc(doc: ^Document, override := false) -> (applied: int, err: os.Error) {
	if doc == nil {
		return 0, nil
	}
	for entry in doc.entries {
		if !override {
			existing, found := os.lookup_env(entry.key, context.allocator)
			if found {
				delete(existing, context.allocator)
				continue
			}
		}
		serr := os.set_env(entry.key, entry.value)
		if serr != nil {
			return applied, serr
		}
		applied += 1
	}
	return applied, nil
}

// load_file parses path and applies its entries to the process environment.
@(require_results)
load_file :: proc(
	path: string,
	opts := DEFAULT_OPTIONS,
	override := false,
	allocator := context.allocator,
) -> (applied: int, err: Load_Error) {
	doc, perr := parse_file(path, opts, true, allocator)
	defer document_destroy(&doc)
	if perr.kind != .None {
		if perr.kind == .Io_Error {
			return 0, .Io_Error
		}
		if perr.kind == .Alloc_Error {
			return 0, .Alloc_Error
		}
		return 0, .Syntax_Error
	}
	count, serr := apply_to_env(&doc, override)
	if serr != nil {
		return count, .Env_Error
	}
	return count, .None
}
