package ono

import "base:runtime"
import "core:os"
import "core:strings"
import server "onaz:net/http/server"

@(private)
path_has_nul :: proc(path: string) -> bool {
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return true
		}
	}
	return false
}

@(private)
probe_regular_file :: proc(path: string, alloc: runtime.Allocator) -> (fi: os.File_Info, status: u16) {
	if len(path) == 0 || path_has_nul(path) {
		return {}, 403
	}
	info, stat_err := os.stat(path, alloc)
	if stat_err != nil {
		return {}, 404
	}
	if info.type != .Regular {
		os.file_info_delete(info, alloc)
		return {}, 403
	}
	return info, 0
}

// send_file streams the regular file at path, honoring Range, If-Range and If-None-Match request headers.
// Fails: 403 for an empty, NUL-bearing or non-regular path; 404 when missing or unreadable; 500 for a nil
// context or in a blocking handler (no raw response there). On success it returns streamed().
// Memory: path is read by the engine before the call returns. Thread: request loop only.
// See: static_dir, streamed, bytes
send_file :: proc(c: ^Ctx($S), path: string, opts := server.DEFAULT_SEND_FILE_OPTIONS) -> Res {
	if c == nil {
		return Http_Error{status = 500, message = "invalid context"}
	}
	if c.raw_resp.server == nil {
		return Http_Error{status = 500, message = "send_file is not available in a blocking handler"}
	}
	fi, status := probe_regular_file(path, c.arena)
	if status != 0 {
		if status == 403 {
			return Http_Error{status = 403, message = "forbidden"}
		}
		return Http_Error{status = 404, message = "file not found"}
	}
	defer os.file_info_delete(fi, c.arena)
	rerr := server.response_send_file(c.raw_resp, path, c.req_headers, opts)
	if rerr != .None {
		if rerr == .Closed {
			c._stream_open = true
			return streamed()
		}
		return Http_Error{status = 404, message = "file not found"}
	}
	c._stream_open = true
	return streamed()
}

@(private)
static_prefix_matches :: proc(prefix, path: string) -> bool {
	if prefix == "/" {
		return len(path) > 0 && path[0] == '/'
	}
	n := len(prefix)
	if len(path) < n || path[:n] != prefix {
		return false
	}
	return len(path) == n || path[n] == '/'
}

@(private)
static_dir_handler :: proc(c: ^Ctx($S)) -> Res {
	if c == nil || c._root == nil {
		return Http_Error{status = 404, message = "not found"}
	}
	root := c._root
	best := -1
	best_len := -1
	for &mount, i in root.static_mounts {
		if len(mount.prefix) <= best_len {
			continue
		}
		if !static_prefix_matches(mount.prefix, c.path) {
			continue
		}
		best = i
		best_len = len(mount.prefix)
	}
	if best < 0 {
		return Http_Error{status = 404, message = "not found"}
	}
	mount := root.static_mounts[best]
	rel := c.path
	if mount.prefix != "/" {
		rel = c.path[len(mount.prefix):]
	}
	if len(rel) == 0 {
		return Http_Error{status = 404, message = "not found"}
	}
	abs_path, ok := server.resolve_safe_path(mount.root_dir, rel, c.arena)
	if !ok {
		return Http_Error{status = 403, message = "forbidden"}
	}
	return send_file(c, abs_path, mount.opts)
}

@(private)
static_route_pattern :: proc(prefix: string, alloc: runtime.Allocator) -> (string, bool) {
	builder := strings.builder_make(alloc)
	defer strings.builder_destroy(&builder)
	if prefix == "/" {
		strings.write_string(&builder, "/*path")
	} else {
		strings.write_string(&builder, prefix)
		strings.write_string(&builder, "/*path")
	}
	pattern, perr := strings.clone(strings.to_string(builder), alloc)
	if perr != nil {
		return "", false
	}
	return pattern, true
}

// static_dir registers GET prefix/*path to serve regular files from root_dir (which must exist
// at request time), resolving each path safely under it and sending it like send_file.
// Fails: false for a nil app or group, an empty or bad prefix or root_dir, or after start.
// Missing files answer 404; paths escaping root_dir answer 403. prefix and root_dir are copied.
// Memory: freed with the app at app_destroy. See: send_file
static_dir :: proc(
	app: ^App($S),
	prefix: string,
	root_dir: string,
	opts := server.DEFAULT_SEND_FILE_OPTIONS,
) -> bool {
	root := app_root(app)
	if root == nil || len(prefix) == 0 || prefix[0] != '/' || len(root_dir) == 0 {
		return false
	}
	if !app_writable(root, "static_dir", prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if prefix[i] == 0 || prefix[i] == ':' || prefix[i] == '*' {
			return false
		}
	}
	alloc := root.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	trimmed := prefix
	for len(trimmed) > 1 && trimmed[len(trimmed) - 1] == '/' {
		trimmed = trimmed[:len(trimmed) - 1]
	}
	prefix_copy, perr := strings.clone(trimmed, alloc)
	if perr != nil {
		return false
	}
	root_copy, rerr := strings.clone(root_dir, alloc)
	if rerr != nil {
		delete(prefix_copy, alloc)
		return false
	}
	pattern, pok := static_route_pattern(trimmed, alloc)
	if !pok {
		delete(prefix_copy, alloc)
		delete(root_copy, alloc)
		return false
	}
	mount := Static_Mount{prefix = prefix_copy, root_dir = root_copy, opts = opts}
	if _, aerr := append(&root.static_mounts, mount); aerr != nil {
		delete(prefix_copy, alloc)
		delete(root_copy, alloc)
		delete(pattern, alloc)
		return false
	}
	handler := proc(c: ^Ctx(S)) -> Res {
		return static_dir_handler(c)
	}
	get(root, pattern, handler)
	delete(pattern, alloc)
	root.compiled = false
	return true
}
