// Deterministic 2-space JSON manifest upsert for Linux releases
// (`linux-manifest.json`), compatible with POSIX shell awk parsers
// and `install.sh` / online setup scripts.
package pack_core

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:sort"
import "core:strings"

Artifact_Meta :: struct {
	file:    string,
	version: string,
	sha256:  string,
	size:    u64,
}

Part_Stats :: struct {
	size:  u64,
	files: u32,
}

@(private = "file")
Named_Artifact :: struct {
	key:  string,
	meta: Artifact_Meta,
}

@(private = "file")
Named_Part :: struct {
	key:   string,
	stats: Part_Stats,
}

// collect_part_stats tallies uncompressed byte size and file counts per part.
@(require_results)
collect_part_stats :: proc(files: []File_Entry, allocator := context.allocator) -> (map[string]Part_Stats, Error) {
	m, aerr := make(map[string]Part_Stats, 8, allocator)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	for f in files {
		if len(f.part) == 0 {
			continue
		}
		cur := m[f.part]
		cur.size += u64(len(f.data))
		cur.files += 1
		m[f.part] = cur
	}
	return m, .None
}

// manifest_upsert reads <dir>/<manifest_file> when present and matching
// version, updates artifacts[artifact_key] (and parts if non-nil), and
// writes clean 2-space pretty JSON atomically.
@(require_results)
manifest_upsert :: proc(
	dir, manifest_file, version, glibc, arch, artifact_key: string,
	meta: Artifact_Meta,
	parts: map[string]Part_Stats = nil,
) -> Error {
	if len(dir) == 0 || len(version) == 0 || len(artifact_key) == 0 {
		return .Bad_Input
	}
	fname := manifest_file if len(manifest_file) > 0 else "linux-manifest.json"
	path := fmt.aprintf("%s/%s", strings.trim_right(dir, "/\\"), fname, allocator = context.temp_allocator)
	if len(path) == 0 {
		return .Alloc_Failed
	}

	artifacts := make(map[string]Artifact_Meta, 8, context.temp_allocator)
	merged_parts := make(map[string]Part_Stats, 8, context.temp_allocator)
	load_matching_manifest(path, version, &artifacts, &merged_parts)
	if parts != nil {
		for k, v in parts {
			merged_parts[k] = v
		}
	}
	artifacts[artifact_key] = meta

	text := render_manifest_json(version, glibc, arch, artifacts, merged_parts, context.temp_allocator)
	return write_file_atomic(path, transmute([]u8)text)
}

@(private = "file")
load_matching_manifest :: proc(path, want_version: string, artifacts: ^map[string]Artifact_Meta, parts: ^map[string]Part_Stats) {
	raw, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil {
		return
	}
	doc, jerr := json.parse(raw, .JSON, true, context.temp_allocator)
	if jerr != .None {
		return
	}
	root, is_obj := doc.(json.Object)
	if !is_obj {
		return
	}
	ver_val, has_ver := root["version"]
	ver_str, is_str := ver_val.(json.String)
	if !has_ver || !is_str || ver_str != want_version {
		return
	}
	if art_val, has_art := root["artifacts"]; has_art {
		if art_obj, ok := art_val.(json.Object); ok {
			for k, v in art_obj {
				if item_obj, item_ok := v.(json.Object); item_ok {
					artifacts^[k] = parse_artifact_obj(item_obj)
				}
			}
		}
	}
	if part_val, has_part := root["parts"]; has_part {
		if part_obj, ok := part_val.(json.Object); ok {
			for k, v in part_obj {
				if p_obj, p_ok := v.(json.Object); p_ok {
					parts^[k] = parse_part_obj(p_obj)
				}
			}
		}
	}
}

@(private = "file")
parse_artifact_obj :: proc(obj: json.Object) -> Artifact_Meta {
	m: Artifact_Meta
	if v, ok := obj["file"]; ok {
		if s, is_s := v.(json.String); is_s { m.file = s }
	}
	if v, ok := obj["version"]; ok {
		if s, is_s := v.(json.String); is_s { m.version = s }
	}
	if v, ok := obj["sha256"]; ok {
		if s, is_s := v.(json.String); is_s { m.sha256 = s }
	}
	if v, ok := obj["size"]; ok {
		switch n in v {
		case json.Integer:
			if n >= 0 { m.size = u64(n) }
		case json.Float:
			if n >= 0 { m.size = u64(n) }
		case json.Null, json.Boolean, json.String, json.Array, json.Object:
		}
	}
	return m
}

@(private = "file")
parse_part_obj :: proc(obj: json.Object) -> Part_Stats {
	ps: Part_Stats
	if v, ok := obj["size"]; ok {
		switch n in v {
		case json.Integer:
			if n >= 0 { ps.size = u64(n) }
		case json.Float:
			if n >= 0 { ps.size = u64(n) }
		case json.Null, json.Boolean, json.String, json.Array, json.Object:
		}
	}
	if v, ok := obj["files"]; ok {
		switch n in v {
		case json.Integer:
			if n >= 0 { ps.files = u32(n) }
		case json.Float:
			if n >= 0 { ps.files = u32(n) }
		case json.Null, json.Boolean, json.String, json.Array, json.Object:
		}
	}
	return ps
}

@(private = "file")
render_manifest_json :: proc(
	version, glibc, arch: string,
	artifacts: map[string]Artifact_Meta,
	parts: map[string]Part_Stats,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "{\n")
	write_json_kv(&b, 2, "version", version, true)
	if len(glibc) > 0 {
		write_json_kv(&b, 2, "glibc", glibc, true)
	}
	write_json_kv(&b, 2, "arch", arch, true)

	// Sort parts and artifacts deterministically.
	part_list := make([dynamic]Named_Part, 0, len(parts), context.temp_allocator)
	for k, v in parts {
		append(&part_list, Named_Part{key = k, stats = v})
	}
	sort.quick_sort_proc(part_list[:], proc(a, b: Named_Part) -> int {
		return strings.compare(a.key, b.key)
	})

	art_list := make([dynamic]Named_Artifact, 0, len(artifacts), context.temp_allocator)
	for k, v in artifacts {
		append(&art_list, Named_Artifact{key = k, meta = v})
	}
	sort.quick_sort_proc(art_list[:], proc(a, b: Named_Artifact) -> int {
		return strings.compare(a.key, b.key)
	})

	if len(part_list) > 0 {
		strings.write_string(&b, "  \"parts\": {\n")
		for p, idx in part_list {
			comma := "," if idx + 1 < len(part_list) else ""
			fmt.sbprintf(&b, "    \"%s\": ", p.key)
			strings.write_string(&b, "{ ")
			fmt.sbprintf(&b, "\"size\": %d, \"files\": %d", p.stats.size, p.stats.files)
			strings.write_string(&b, " }")
			strings.write_string(&b, comma)
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, "  },\n")
	}

	strings.write_string(&b, "  \"artifacts\": {\n")
	for a, idx in art_list {
		fmt.sbprintf(&b, "    \"%s\": ", a.key)
		strings.write_string(&b, "{\n")
		write_json_kv(&b, 6, "file", a.meta.file, true)
		if len(a.meta.version) > 0 {
			write_json_kv(&b, 6, "version", a.meta.version, true)
		}
		write_json_kv(&b, 6, "sha256", a.meta.sha256, true)
		fmt.sbprintf(&b, "      \"size\": %d\n", a.meta.size)
		comma := "," if idx + 1 < len(art_list) else ""
		strings.write_string(&b, "    }")
		strings.write_string(&b, comma)
		strings.write_byte(&b, '\n')
	}
	strings.write_string(&b, "  }\n}\n")
	return strings.to_string(b)
}

@(private = "file")
write_json_kv :: proc(b: ^strings.Builder, indent: int, key, val: string, comma: bool) {
	for _ in 0 ..< indent {
		strings.write_byte(b, ' ')
	}
	strings.write_byte(b, '"')
	strings.write_string(b, key)
	strings.write_string(b, "\": \"")
	for i in 0 ..< len(val) {
		ch := val[i]
		if ch == '"' || ch == '\\' {
			strings.write_byte(b, '\\')
		}
		strings.write_byte(b, ch)
	}
	strings.write_byte(b, '"')
	if comma {
		strings.write_byte(b, ',')
	}
	strings.write_byte(b, '\n')
}
