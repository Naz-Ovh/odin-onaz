package thumbnail

// Fetch (onaz:net/http, size-capped), decode/shrink
// (onaz:gfx/image decode_thumbnail to 96x64 Cover), crash-safe
// cache storage (temp file + sync + rename in the cache dir),
// on-demand load and delete. Fetching blocks the caller: run it on
// a background thread, never the UI or a download thread.

import "base:runtime"
import "core:io"
import "core:mem"
import "core:os"
import gfx_image "onaz:gfx/image"
import http_pkg "onaz:net/http"

map_http_error :: proc(err: http_pkg.Error) -> Error {
	if err == nil {
		return .None
	}
	#partial switch e in err {
	case runtime.Allocator_Error:
		if e != .None {
			return .Out_Of_Memory
		}
		return .None
	case http_pkg.Http_Error:
		#partial switch e {
		case .Body_Too_Large, .Decoded_Body_Too_Large:
			return .Too_Large
		case .Bad_Url, .Unsupported_Scheme:
			return .Bad_Url
		case .None:
			return .None
		case:
			return .Http
		}
	case:
		return .Http
	}
	return .Http
}

map_os_error :: proc(err: os.Error) -> Error {
	if err == nil {
		return .None
	}
	if err == os.General_Error.Not_Exist {
		return .Not_Found
	}
	return .Io
}

// fetch_thumbnail downloads url once (redirects followed, decoded
// body capped at MAX_FETCH_BYTES) and returns the raw bytes. The
// caller owns them. Blocking: call off the UI thread.
@(require_results)
fetch_thumbnail :: proc(url: string, allocator: mem.Allocator = context.allocator) -> ([]u8, Error) {
	if len(url) == 0 {
		return nil, .Bad_Url
	}
	req := http_pkg.Request{method = .GET, url = url}
	opts := http_pkg.Redirect_Options{
		max_body_bytes = MAX_FETCH_BYTES,
		decode_content_encoding = true,
		max_decoded_bytes = MAX_FETCH_BYTES,
	}
	resp, body, ferr := http_pkg.fetch_with_redirects(req, opts, allocator)
	if ferr != nil {
		return nil, map_http_error(ferr)
	}
	defer http_pkg.free_response(resp, allocator)
	defer delete(body, allocator)
	if resp.status < 200 || resp.status >= 300 {
		return nil, .Http_Status
	}
	if len(body) > MAX_FETCH_BYTES {
		return nil, .Too_Large
	}
	out, merr := make([]u8, len(body), allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	copy(out, body)
	return out, .None
}

write_all_atomic :: proc(cache_dir: string, final_path: string, data: []u8, allocator: mem.Allocator) -> Error {
	if merr := os.make_directory_all(cache_dir); merr != nil && merr != .Exist {
		return map_os_error(merr)
	}
	tmp, terr := os.create_temp_file(cache_dir, ".fdmthumb-*")
	if terr != nil {
		return map_os_error(terr)
	}
	tmp_owned, oerr := clone_string(os.name(tmp), allocator)
	if oerr != .None {
		_ = os.close(tmp)
		_ = os.remove(os.name(tmp))
		return oerr
	}
	defer delete(tmp_owned, allocator)
	closed := false
	defer if !closed {
		_ = os.close(tmp)
	}
	sent := 0
	for sent < len(data) {
		n, werr := os.write(tmp, data[sent:])
		if werr != nil {
			_ = os.remove(tmp_owned)
			return map_os_error(werr)
		}
		if n == 0 {
			_ = os.remove(tmp_owned)
			return map_os_error(os.Error(io.Error.Short_Write))
		}
		sent += n
	}
	if serr := os.sync(tmp); serr != nil {
		_ = os.remove(tmp_owned)
		return map_os_error(serr)
	}
	if cerr := os.close(tmp); cerr != nil {
		closed = true
		_ = os.remove(tmp_owned)
		return map_os_error(cerr)
	}
	closed = true
	if rerr := os.rename(tmp_owned, final_path); rerr != nil {
		_ = os.remove(tmp_owned)
		return map_os_error(rerr)
	}
	return .None
}

clone_string :: proc(s: string, allocator: mem.Allocator) -> (string, Error) {
	out, err := make([]u8, len(s), allocator)
	if err != nil {
		return "", .Out_Of_Memory
	}
	copy(out, s)
	return string(out), .None
}

// store_thumbnail_bytes decodes image bytes, shrinks the result to
// THUMB_WIDTH x THUMB_HEIGHT Cover, and stores it crash-safe in the
// cache. Corrupt or oversized input stores nothing.
@(require_results)
store_thumbnail_bytes :: proc(cache_dir: string, download_id: u64, data: []u8, allocator: mem.Allocator = context.allocator) -> Error {
	if len(data) > MAX_FETCH_BYTES {
		return .Too_Large
	}
	img, derr := gfx_image.decode_thumbnail(data, THUMB_WIDTH, THUMB_HEIGHT, .Cover, allocator)
	if derr != .None {
		return map_decode_error(derr)
	}
	defer gfx_image.image_free(&img, allocator)
	encoded, eerr := encode_image(img, allocator)
	if eerr != .None {
		return eerr
	}
	defer delete(encoded, allocator)
	path, perr := cache_path(cache_dir, download_id, allocator)
	if perr != .None {
		return perr
	}
	defer delete(path, allocator)
	return write_all_atomic(cache_dir, path, encoded, allocator)
}

// fetch_and_store fetches url once and caches the shrunk result.
// When a cache file already exists it does nothing (fetch once).
// Blocking: call off the UI thread.
@(require_results)
fetch_and_store :: proc(cache_dir: string, download_id: u64, url: string, allocator: mem.Allocator = context.allocator) -> Error {
	if thumbnail_cached(cache_dir, download_id) {
		return .None
	}
	body, ferr := fetch_thumbnail(url, allocator)
	if ferr != .None {
		return ferr
	}
	defer delete(body, allocator)
	return store_thumbnail_bytes(cache_dir, download_id, body, allocator)
}

// thumbnail_cached reports whether a cache file exists (no read).
thumbnail_cached :: proc(cache_dir: string, download_id: u64) -> bool {
	path, perr := cache_path(cache_dir, download_id, context.temp_allocator)
	if perr != .None {
		return false
	}
	return os.exists(path)
}

// load_thumbnail reads and validates the cached tile on demand.
// Missing file: ({}, false, None). Corrupt file: ({}, false,
// Corrupt_Cache) so the UI shows its type tile. Release a found
// image with gfx_image.image_free.
@(require_results)
load_thumbnail :: proc(cache_dir: string, download_id: u64, allocator: mem.Allocator = context.allocator) -> (gfx_image.Canvas_Image, bool, Error) {
	path, perr := cache_path(cache_dir, download_id, allocator)
	if perr != .None {
		return {}, false, perr
	}
	defer delete(path, allocator)
	data, rerr := os.read_entire_file(path, allocator)
	if rerr != nil {
		if rerr == os.General_Error.Not_Exist {
			return {}, false, .None
		}
		return {}, false, map_os_error(rerr)
	}
	defer delete(data, allocator)
	img, derr := decode_cached(data, allocator)
	if derr != .None {
		return {}, false, derr
	}
	return img, true, .None
}

// delete_thumbnail removes the cached tile (a missing file is ok).
// Call when the download is removed.
@(require_results)
delete_thumbnail :: proc(cache_dir: string, download_id: u64, allocator: mem.Allocator = context.allocator) -> Error {
	path, perr := cache_path(cache_dir, download_id, allocator)
	if perr != .None {
		return perr
	}
	defer delete(path, allocator)
	rerr := os.remove(path)
	if rerr != nil && rerr != os.General_Error.Not_Exist {
		return map_os_error(rerr)
	}
	return .None
}
