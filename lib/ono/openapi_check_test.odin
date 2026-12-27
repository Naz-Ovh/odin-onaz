package ono

import oa_core "onaz:ono/middleware/openapi"
import vmem "core:mem/virtual"
import "core:strings"
import "core:testing"
import njson "onaz:encoding/njson"

// This file holds the checker of the tests: it reads a document with njson and checks the rules of
// OpenAPI 3.1 that matter here (required keys, every path parameter declared, unique ids, valid references).

@(private = "file")
OPERATION_KEYS :: [?]string{"get", "put", "post", "delete", "options", "head", "patch", "trace"}

@(private = "file")
Check :: struct {
	t:   ^testing.T,
	doc: ^njson.Document,
}

@(private = "file")
get_obj :: proc(doc: ^njson.Document, id: njson.Node_Id, key: string) -> (njson.Node_Id, bool) {
	if njson.node_kind(doc, id) != .Object {
		return njson.NO_NODE, false
	}
	return njson.object_get(doc, id, key)
}

@(private = "file")
get_str :: proc(doc: ^njson.Document, id: njson.Node_Id, key: string) -> (string, bool) {
	v, ok := get_obj(doc, id, key)
	if !ok {
		return "", false
	}
	return njson.node_as_string(doc, v)
}

// doc_str_at returns the text at a path of keys, such as ("paths", "/a", "get", "summary").
doc_str_at :: proc(doc: ^njson.Document, keys: ..string) -> (string, bool) {
	id := doc.root
	for key in keys {
		next, ok := get_obj(doc, id, key)
		if !ok {
			return "", false
		}
		id = next
	}
	return njson.node_as_string(doc, id)
}

// template_names returns the `{name}` parts of an OpenAPI path.
@(private = "file")
template_names :: proc(path: string, out: ^[dynamic]string) {
	rest := path
	for {
		open := strings.index_byte(rest, '{')
		if open < 0 {
			return
		}
		close := strings.index_byte(rest[open:], '}')
		if close < 0 {
			return
		}
		append(out, rest[open + 1:open + close])
		rest = rest[open + close + 1:]
	}
}

@(private = "file")
check_operation :: proc(c: ^Check, path, method: string, op: njson.Node_Id, names: []string, ids: ^map[string]bool, loc := #caller_location) {
	t := c.t
	doc := c.doc
	what := strings.concatenate({method, " ", path})
	resp, has_resp := get_obj(doc, op, "responses")
	testing.expectf(t, has_resp && njson.node_len(doc, resp) > 0, "%s: responses is missing or empty", what, loc = loc)
	if has_resp {
		it := njson.object_iter(doc, resp)
		for code, val in njson.object_iter_next(&it) {
			numeric := len(code) == 3 && code[0] >= '1' && code[0] <= '5'
			testing.expectf(t, numeric || code == "default", "%s: bad response key %q", what, code, loc = loc)
			_, has_desc := get_str(doc, val, "description")
			testing.expectf(t, has_desc, "%s: response %s has no description", what, code, loc = loc)
		}
	}
	if id, has_id := get_str(doc, op, "operationId"); has_id {
		testing.expectf(t, !ids[id], "%s: operationId %q is not unique", what, id, loc = loc)
		ids[id] = true
	}
	declared := make([dynamic]string)
	if params, has := get_obj(doc, op, "parameters"); has {
		it := njson.array_iter(doc, params)
		for p in njson.array_iter_next(&it) {
			name, _ := get_str(doc, p, "name")
			place, _ := get_str(doc, p, "in")
			_, has_schema := get_obj(doc, p, "schema")
			testing.expectf(t, len(name) > 0 && has_schema, "%s: a parameter has no name or schema", what, loc = loc)
			testing.expectf(t, place == "path" || place == "query" || place == "header" || place == "cookie", "%s: bad place %q", what, place, loc = loc)
			if place == "path" {
				req, _ := get_obj(doc, p, "required")
				b, _ := njson.node_as_bool(doc, req)
				testing.expectf(t, b, "%s: path parameter %s is not required", what, name, loc = loc)
				append(&declared, name)
			}
		}
	}
	for name in names {
		found := false
		for d in declared {
			found = found || d == name
		}
		testing.expectf(t, found, "%s: path parameter %s is not declared", what, name, loc = loc)
	}
	testing.expectf(t, len(declared) == len(names), "%s: %d path parameters declared, the path has %d", what, len(declared), len(names), loc = loc)
	if rb, has := get_obj(doc, op, "requestBody"); has {
		_, has_content := get_obj(doc, rb, "content")
		testing.expectf(t, has_content, "%s: requestBody has no content", what, loc = loc)
	}
}

// check_references checks that every `$ref` of the text points at an existing schema of components.
@(private = "file")
check_references :: proc(c: ^Check, text: string, loc := #caller_location) {
	prefix := `"$ref":"#/components/schemas/`
	schemas, has := get_obj(c.doc, c.doc.root, "components")
	if has {
		schemas, has = get_obj(c.doc, schemas, "schemas")
	}
	rest := text
	for {
		at := strings.index(rest, prefix)
		if at < 0 {
			return
		}
		rest = rest[at + len(prefix):]
		end := strings.index_byte(rest, '"')
		name := rest[:end]
		found := false
		if has {
			_, found = njson.object_get(c.doc, schemas, name)
		}
		testing.expectf(c.t, found, "reference to a missing schema %q", name, loc = loc)
	}
}

// check_document checks a whole OpenAPI document and returns its parsed form, which the caller destroys.
check_document :: proc(t: ^testing.T, text: string, loc := #caller_location) -> (njson.Document, bool) {
	doc, perr := njson.parse(text)
	if perr.code != .None {
		at := int(perr.offset)
		testing.expectf(t, false, "the document is not JSON: %v, near: %s", perr, text[max(at - 80, 0):min(at + 40, len(text))], loc = loc)
		return doc, false
	}
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		return doc, false
	}
	defer vmem.arena_destroy(&arena)
	context.allocator = vmem.arena_allocator(&arena) // The checker's own memory goes away with the arena.
	c := Check{t = t, doc = &doc}
	version, _ := get_str(&doc, doc.root, "openapi")
	testing.expect_value(t, version, "3.1.0", loc = loc)
	info, has_info := get_obj(&doc, doc.root, "info")
	_, has_title := get_str(&doc, info, "title")
	_, has_ver := get_str(&doc, info, "version")
	testing.expectf(t, has_info && has_title && has_ver, "info needs a title and a version", loc = loc)
	paths, has_paths := get_obj(&doc, doc.root, "paths")
	testing.expectf(t, has_paths, "paths is missing", loc = loc)
	ids := make(map[string]bool)
	shapes := make(map[string]string)
	if has_paths {
		it := njson.object_iter(&doc, paths)
		for path, item in njson.object_iter_next(&it) {
			testing.expectf(t, len(path) > 0 && path[0] == '/', "a path must start with a slash: %q", path, loc = loc)
			names := make([dynamic]string)
			template_names(path, &names)
			// Two paths of one shape (names aside) are the same templated path for OpenAPI 3.1.
			shape := make([dynamic]u8)
			shaped := true
			oa_core.shape_of(path, &shape, &shaped)
			other, taken := shapes[string(shape[:])]
			testing.expectf(t, !taken, "paths %q and %q have the same shape", other, path, loc = loc)
			shapes[string(shape[:])] = path
			oit := njson.object_iter(&doc, item)
			for method, op in njson.object_iter_next(&oit) {
				valid := false
				for k in OPERATION_KEYS {
					valid = valid || k == method
				}
				testing.expectf(t, valid, "%s: %q is not an operation", path, method, loc = loc)
				check_operation(&c, path, method, op, names[:], &ids, loc)
			}
		}
	}
	check_references(&c, text, loc)
	return doc, true
}
