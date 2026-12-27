// Static site JSON renderer and atomic export writers.
package docs_ir

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// render_site_json serializes the full catalog for the static website.
render_site_json :: proc(cat: ^Catalog, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	if cat == nil {
		strings.write_string(&b, "{\"site\":{},\"sections\":[],\"package_groups\":[],\"search\":[]}\n")
		return strings.to_string(b)
	}
	strings.write_string(&b, "{\"site\":")
	json_write_site(&b, &cat.site)
	strings.write_string(&b, ",\"sections\":[")
	for section, idx in cat.sections {
		if idx > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, "{\"id\":")
		json_write_string(&b, section.id)
		strings.write_string(&b, ",\"folder\":")
		json_write_string(&b, section.folder)
		strings.write_string(&b, ",\"title\":")
		json_write_string(&b, section.title)
		strings.write_string(&b, ",\"pages\":[")
		for pidx in 0 ..< len(section.pages) {
			if pidx > 0 {
				strings.write_byte(&b, ',')
			}
			page := &section.pages[pidx]
			json_write_page(&b, cat, page, allocator)
		}
		strings.write_string(&b, "]}")
	}
	for lib in cat.libraries {
		for section in lib.sections {
			strings.write_string(&b, ",{\"id\":")
			json_write_string(&b, section.id)
			strings.write_string(&b, ",\"folder\":")
			json_write_string(&b, section.folder)
			strings.write_string(&b, ",\"title\":")
			json_write_string(&b, section.title)
			strings.write_string(&b, ",\"pages\":[")
			for pidx in 0 ..< len(section.pages) {
				if pidx > 0 {
					strings.write_byte(&b, ',')
				}
				page := &section.pages[pidx]
				json_write_page(&b, cat, page, allocator)
			}
			strings.write_string(&b, "]}")
		}
	}
	strings.write_string(&b, "],\"package_groups\":")
	json_write_package_groups(&b, cat.package_groups)
	strings.write_string(&b, ",\"search\":")
	json_write_search(&b, cat, allocator)
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

// write_text_if_changed writes content only when the file content differs.
@(private)
write_text_if_changed :: proc(path: string, content: string, allocator: runtime.Allocator) -> (bool, Load_Error) {
	if os.exists(path) {
		existing, rerr := os.read_entire_file_from_path(path, allocator)
		if rerr == nil {
			same := string(existing) == content
			delete(existing, allocator)
			if same {
				return false, {}
			}
		}
	}
	err := write_text_atomic(path, content, allocator)
	if len(err.message) > 0 {
		return false, err
	}
	return true, {}
}

@(private)
write_text_atomic :: proc(path: string, content: string, allocator: runtime.Allocator) -> Load_Error {
	if len(path) == 0 {
		return make_load_error("", 0, 0, "output path is empty", allocator)
	}
	dir := os.dir(path)
	if len(dir) > 0 && dir != "." && !os.exists(dir) {
		if derr := os.make_directory_all(dir); derr != nil {
			return make_load_error(path, 0, 0, "cannot create parent directory", allocator)
		}
	}
	tmp_path := fmt.aprintf("%s.tmp", path, allocator = allocator)
	defer delete(tmp_path, allocator)
	if werr := os.write_entire_file(tmp_path, content); werr != nil {
		_ = os.remove(tmp_path)
		return make_load_error(path, 0, 0, "cannot write output file", allocator)
	}
	if rerr := os.rename(tmp_path, path); rerr != nil {
		_ = os.remove(tmp_path)
		return make_load_error(path, 0, 0, "cannot replace output file", allocator)
	}
	return {}
}

@(private)
export_llms_bundle :: proc(cat: ^Catalog, dir: string, allocator: runtime.Allocator) -> Load_Error {
	llms_path, jerr := filepath.join({dir, "llms.txt"}, allocator)
	if jerr != nil {
		return make_load_error(dir, 0, 0, "cannot build llms.txt path", allocator)
	}
	defer delete(llms_path, allocator)
	llms_text := render_llms_txt(cat, allocator)
	defer delete(llms_text, allocator)
	if _, err := write_text_if_changed(llms_path, llms_text, allocator); len(err.message) > 0 {
		return err
	}
	full_path, ferr := filepath.join({dir, "llms-full.txt"}, allocator)
	if ferr != nil {
		return make_load_error(dir, 0, 0, "cannot build llms-full.txt path", allocator)
	}
	defer delete(full_path, allocator)
	full_text := render_llms_full_txt(cat, allocator)
	defer delete(full_text, allocator)
	_, werr := write_text_if_changed(full_path, full_text, allocator)
	return werr
}

// export_site writes the JSON bundle and the optional llms.txt directory atomically.
@(require_results)
export_site :: proc(
	cat: ^Catalog,
	json_out_path: string,
	llms_dir := "",
	allocator := context.allocator,
) -> Load_Error {
	if cat == nil {
		return make_load_error(json_out_path, 0, 0, "catalog is nil", allocator)
	}
	json_text := render_site_json(cat, allocator)
	defer delete(json_text, allocator)
	if _, err := write_text_if_changed(json_out_path, json_text, allocator); len(err.message) > 0 {
		return err
	}
	if len(llms_dir) > 0 {
		if err := export_llms_bundle(cat, llms_dir, allocator); len(err.message) > 0 {
			return err
		}
	}
	return {}
}
