// Implementation of the onaz docs/man subcommands.
package main
import "core:fmt"
import "core:strings"
import vmem "core:mem/virtual"
import docs_ir "../docs_ir"
Read_Args :: struct {
	positionals:     [dynamic]string,
	content_dir:     string,
	has_content_dir: bool,
}
Catalog_Guard :: struct {
	live:     docs_ir.Loaded_Catalog,
	use_live: bool,
}
Admin_Mode :: enum {
	Validate,
	Export,
	Codegen,
	Check_Examples,
}
Admin_Options :: struct {
	content_dir: string,
	json_out:    string,
	llms_dir:    string,
	site_dir:    string,
	out:         string,
}
free_issues :: proc(issues: []string) {
	if len(issues) == 0 {
		return
	}
	for issue in issues {
		delete(issue)
	}
	delete(issues)
}
report_load_error :: proc(label: string, err: ^docs_ir.Load_Error) {
	if len(err.file) > 0 && err.line > 0 {
		fmt.eprintfln("onaz: %s: %s:%d:%d: %s", label, err.file, err.line, err.col, err.message)
	} else if len(err.file) > 0 {
		fmt.eprintfln("onaz: %s: %s: %s", label, err.file, err.message)
	} else {
		fmt.eprintfln("onaz: %s: %s", label, err.message)
	}
}
// load_validated_live loads YAML from content_dir and validates the catalog.
@(require_results)
load_validated_live :: proc(content_dir: string, label: string) -> (loaded: docs_ir.Loaded_Catalog, ok: bool) {
	if len(content_dir) == 0 {
		fmt.eprintfln("onaz: %s: content directory is empty", label)
		return {}, false
	}
	lc, lerr := docs_ir.load_catalog(content_dir)
	if len(lerr.message) > 0 {
		report_load_error(label, &lerr)
		docs_ir.load_error_destroy(&lerr)
		return {}, false
	}
	issues, valid := docs_ir.validate_catalog(&lc.catalog)
	if !valid {
		fmt.eprintfln("onaz: %s: catalog validation failed:", label)
		for issue in issues {
			fmt.eprintfln("  %s", issue)
		}
		free_issues(issues)
		docs_ir.loaded_catalog_destroy(&lc)
		return {}, false
	}
	free_issues(issues)
	return lc, true
}
@(require_results)
open_catalog_guard :: proc(content_dir: string, use_live: bool) -> (guard: Catalog_Guard, ok: bool) {
	if !use_live {
		return {}, true
	}
	lc, loaded := load_validated_live(content_dir, "catalog")
	if !loaded {
		return {}, false
	}
	return Catalog_Guard{live = lc, use_live = true}, true
}
@(require_results)
catalog_of :: proc(guard: ^Catalog_Guard) -> ^docs_ir.Catalog {
	if guard.use_live {
		return &guard.live.catalog
	}
	return &EMBEDDED_CATALOG
}
close_catalog_guard :: proc(guard: ^Catalog_Guard) {
	if guard.use_live {
		docs_ir.loaded_catalog_destroy(&guard.live)
		guard.use_live = false
	}
}
destroy_read_args :: proc(r: ^Read_Args) {
	delete(r.positionals)
	r^ = {}
}
@(require_results)
parse_read_args :: proc(args: []string, allocator := context.allocator) -> (out: Read_Args, ok: bool) {
	out.positionals.allocator = allocator
	i := 0
	for i < len(args) {
		arg := args[i]
		switch {
		case arg == "--content-dir":
			if i + 1 >= len(args) {
				fmt.eprintln("onaz: --content-dir requires a directory")
				delete(out.positionals)
				return {}, false
			}
			out.content_dir = args[i + 1]
			out.has_content_dir = true
			i += 2
		case strings.has_prefix(arg, "--content-dir="):
			out.content_dir = arg[len("--content-dir="):]
			out.has_content_dir = true
			i += 1
		case:
			append(&out.positionals, arg)
			i += 1
		}
	}
	if out.has_content_dir && len(out.content_dir) == 0 {
		fmt.eprintln("onaz: --content-dir requires a non-empty directory")
		delete(out.positionals)
		return {}, false
	}
	return out, true
}
@(private)
short_package_match :: proc(pkg: ^docs_ir.Package_Spec, query: string) -> bool {
	if len(query) == 0 {
		return false
	}
	if len(pkg.import_path) > len(query) {
		cut := len(pkg.import_path) - len(query)
		if pkg.import_path[cut - 1] == ':' && strings.equal_fold(pkg.import_path[cut:], query) {
			return true
		}
	}
	if len(pkg.path) > len(query) {
		cut := len(pkg.path) - len(query)
		if pkg.path[cut - 1] == '/' && strings.equal_fold(pkg.path[cut:], query) {
			return true
		}
	}
	return false
}
@(require_results)
find_package_ext :: proc(cat: ^docs_ir.Catalog, query: string) -> (pkg: ^docs_ir.Package_Spec, group: ^docs_ir.Package_Group, ok: bool) {
	pkg, group, ok = docs_ir.find_package(cat, query)
	if ok {
		return pkg, group, true
	}
	if cat == nil || len(query) == 0 {
		return nil, nil, false
	}
	for gi in 0 ..< len(cat.package_groups) {
		grp := &cat.package_groups[gi]
		for pi in 0 ..< len(grp.packages) {
			candidate := &grp.packages[pi]
			if short_package_match(candidate, query) {
				return candidate, grp, true
			}
		}
	}
	return nil, nil, false
}
// render_detail_token renders one details token or reports not found.
@(require_results)
render_detail_token :: proc(cat: ^docs_ir.Catalog, token: string, allocator := context.allocator) -> (string, bool) {
	if token == "llms.txt" {
		return docs_ir.render_llms_txt(cat, allocator), true
	}
	if token == "llms-full.txt" {
		return docs_ir.render_llms_full_txt(cat, allocator), true
	}
	if page, ok := docs_ir.find_page(cat, token); ok {
		return docs_ir.render_page(cat, page, allocator), true
	}
	if pkg, group, ok := find_package_ext(cat, token); ok {
		return docs_ir.render_package_detail(cat, pkg, group, allocator), true
	}
	return "", false
}
@(private)
read_opt_value :: proc(args: []string, i: int, has_inline: bool, inline, flag: string) -> (value: string, next: int, ok: bool) {
	if has_inline {
		return inline, i + 1, true
	}
	if i + 1 >= len(args) {
		fmt.eprintfln("onaz: %s requires a value", flag)
		return "", i, false
	}
	return args[i + 1], i + 2, true
}
@(private)
admin_label :: proc(mode: Admin_Mode) -> string {
	switch mode {
	case .Validate:
		return "validate"
	case .Export:
		return "export"
	case .Codegen:
		return "codegen"
	case .Check_Examples:
		return "check-examples"
	}
	return ""
}

@(private)
admin_flag_field :: proc(opts: ^Admin_Options, mode: Admin_Mode, name, arg: string) -> (field: ^string, ok: bool) {
	switch name {
	case "--content-dir":
		return &opts.content_dir, true
	case "--json":
		if mode == .Export {
			return &opts.json_out, true
		}
	case "--llms-dir":
		if mode == .Export {
			return &opts.llms_dir, true
		}
	case "--site-dir":
		if mode == .Export {
			return &opts.site_dir, true
		}
	case "--out":
		if mode == .Codegen {
			return &opts.out, true
		}
	}
	fmt.eprintfln("onaz: %s: unknown argument %s", admin_label(mode), arg)
	return nil, false
}

// parse_admin_args parses flags for validate, export, and codegen.
@(require_results)
parse_admin_args :: proc(args: []string, mode: Admin_Mode) -> (opts: Admin_Options, ok: bool) {
	opts = Admin_Options{
		content_dir = "docs/content",
		json_out    = "docs/website/src/lib/generated/docs-data.json",
		llms_dir    = "docs/website/static",
		site_dir    = "docs/website/static",
		out         = "tools/onaz/docs_embedded_gen.odin",
	}
	i := 0
	for i < len(args) {
		arg := args[i]
		name := arg
		inline := ""
		has_inline := false
		if cut := strings.index_byte(arg, '='); cut >= 0 {
			name = arg[:cut]
			inline = arg[cut + 1:]
			has_inline = true
		}
		field, fok := admin_flag_field(&opts, mode, name, arg)
		if !fok {
			return {}, false
		}
		val, next, vok := read_opt_value(args, i, has_inline, inline, name)
		if !vok {
			return {}, false
		}
		field^ = val
		if name == "--llms-dir" {
			opts.site_dir = val
		}
		i = next
	}
	return opts, true
}

// skip_output reports whether an export path was passed as empty or "none".
skip_output :: proc(path: string) -> bool {
	return len(path) == 0 || path == "none"
}

@(require_results)
cmd_read_index :: proc(args: []string) -> int {
	r, ok := parse_read_args(args)
	if !ok {
		return 2
	}
	defer destroy_read_args(&r)
	guard, gok := open_catalog_guard(r.content_dir, r.has_content_dir)
	if !gok {
		return 1
	}
	defer close_catalog_guard(&guard)
	text := docs_ir.render_index(catalog_of(&guard))
	defer delete(text)
	fmt.print(text)
	return 0
}

@(require_results)
cmd_read_details :: proc(args: []string) -> int {
	r, ok := parse_read_args(args)
	if !ok {
		return 2
	}
	defer destroy_read_args(&r)
	if len(r.positionals) == 0 {
		fmt.eprintln("onaz: details requires at least one key")
		return 1
	}
	guard, gok := open_catalog_guard(r.content_dir, r.has_content_dir)
	if !gok {
		return 1
	}
	defer close_catalog_guard(&guard)
	cat := catalog_of(&guard)
	for arg in r.positionals {
		cursor := arg
		for {
			piece := cursor
			cut := strings.index_byte(cursor, ',')
			if cut >= 0 {
				piece = cursor[:cut]
				cursor = cursor[cut + 1:]
			} else {
				cursor = ""
			}
			token := strings.trim_space(piece)
			if len(token) > 0 {
				text, found := render_detail_token(cat, token)
				if !found {
					fmt.eprintfln("onaz: docs key or package not found: %s", token)
					return 1
				}
				fmt.print(text)
				delete(text)
			}
			if len(cursor) == 0 {
				break
			}
		}
	}
	return 0
}

@(require_results)
cmd_read_pkg :: proc(args: []string) -> int {
	r, ok := parse_read_args(args)
	if !ok {
		return 2
	}
	defer destroy_read_args(&r)
	if len(r.positionals) > 1 {
		fmt.eprintln("onaz: pkg accepts at most one filter")
		return 2
	}
	guard, gok := open_catalog_guard(r.content_dir, r.has_content_dir)
	if !gok {
		return 1
	}
	defer close_catalog_guard(&guard)
	cat := catalog_of(&guard)
	filter := ""
	if len(r.positionals) == 1 {
		filter = r.positionals[0]
	}
	text: string
	if len(filter) == 0 {
		text = docs_ir.render_packages(cat, "")
	} else if _, group_ok := docs_ir.find_package_group(cat, filter); group_ok {
		text = docs_ir.render_packages(cat, filter)
	} else if pkg, group, pkg_ok := find_package_ext(cat, filter); pkg_ok {
		text = docs_ir.render_package_detail(cat, pkg, group)
	} else {
		fmt.eprintfln("onaz: package or group not found: %s", filter)
		return 1
	}
	defer delete(text)
	fmt.print(text)
	return 0
}

@(require_results)
cmd_read_search :: proc(args: []string) -> int {
	r, ok := parse_read_args(args)
	if !ok {
		return 2
	}
	defer destroy_read_args(&r)
	guard, gok := open_catalog_guard(r.content_dir, r.has_content_dir)
	if !gok {
		return 1
	}
	defer close_catalog_guard(&guard)
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	for item, idx in r.positionals {
		if idx > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, item)
	}
	query := strings.to_string(b)
	text := docs_ir.render_search(catalog_of(&guard), query)
	defer delete(text)
	fmt.print(text)
	return 0
}

@(require_results)
cmd_read_llms :: proc(args: []string, full: bool) -> int {
	r, ok := parse_read_args(args)
	if !ok {
		return 2
	}
	defer destroy_read_args(&r)
	if len(r.positionals) > 0 {
		fmt.eprintfln("onaz: unexpected argument %s", r.positionals[0])
		return 2
	}
	guard, gok := open_catalog_guard(r.content_dir, r.has_content_dir)
	if !gok {
		return 1
	}
	defer close_catalog_guard(&guard)
	cat := catalog_of(&guard)
	text: string
	if full {
		text = docs_ir.render_llms_full_txt(cat)
	} else {
		text = docs_ir.render_llms_txt(cat)
	}
	defer delete(text)
	fmt.print(text)
	return 0
}

@(private)
count_page_tree :: proc(pages: []docs_ir.Page, depth := 0) -> int {
	if depth > 64 {
		return 0
	}
	count := len(pages)
	for page in pages {
		if len(page.children) > 0 {
			count += count_page_tree(page.children, depth + 1)
		}
	}
	return count
}

@(require_results)
cmd_validate :: proc(args: []string) -> int {
	opts, ok := parse_admin_args(args, .Validate)
	if !ok {
		return 2
	}
	lc, loaded := load_validated_live(opts.content_dir, "validate")
	if !loaded {
		return 1
	}
	defer docs_ir.loaded_catalog_destroy(&lc)
	pages := 0
	for section in lc.catalog.sections {
		pages += count_page_tree(section.pages)
	}
	for lib in lc.catalog.libraries {
		for section in lib.sections {
			pages += count_page_tree(section.pages)
		}
	}
	pkgs := 0
	for group in lc.catalog.package_groups {
		pkgs += len(group.packages)
	}
	fmt.printf("ok: %d pages, %d packages\n", pages, pkgs)
	return 0
}

@(require_results)
cmd_codegen :: proc(args: []string) -> int {
	opts, ok := parse_admin_args(args, .Codegen)
	if !ok {
		return 2
	}
	lc, loaded := load_validated_live(opts.content_dir, "codegen")
	if !loaded {
		return 1
	}
	defer docs_ir.loaded_catalog_destroy(&lc)
	werr := docs_ir.write_odin_embedded(&lc.catalog, opts.out, "main", "EMBEDDED_CATALOG")
	if len(werr.message) > 0 {
		report_load_error("codegen", &werr)
		docs_ir.load_error_destroy(&werr)
		return 1
	}
	return 0
}

print_largest_files :: proc(sizes: []docs_ir.Export_File_Size) {
	fmt.println("largest files:")
	count := min(10, len(sizes))
	for i in 0 ..< count {
		fmt.printf("%d %s\n", sizes[i].size, sizes[i].rel_path)
	}
}

free_export_sizes :: proc(sizes: []docs_ir.Export_File_Size) {
	for size in sizes {
		delete(size.rel_path)
	}
	delete(sizes)
}

// cmd_export writes website JSON and the small site files from YAML.
@(require_results)
cmd_export :: proc(args: []string) -> int {
	opts, ok := parse_admin_args(args, .Export)
	if !ok {
		return 2
	}
	if len(opts.json_out) == 0 || opts.json_out == "none" {
		fmt.eprintln("onaz: export: json output path is required")
		return 2
	}
	lc, loaded := load_validated_live(opts.content_dir, "export")
	if !loaded {
		return 1
	}
	defer docs_ir.loaded_catalog_destroy(&lc)
	perr := docs_ir.export_site(&lc.catalog, opts.json_out, "")
	if len(perr.message) > 0 {
		report_load_error("export", &perr)
		docs_ir.load_error_destroy(&perr)
		return 1
	}
	if skip_output(opts.site_dir) {
		return 0
	}
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != nil {
		fmt.eprintln("onaz: export: cannot init arena")
		return 1
	}
	defer vmem.arena_destroy(&arena)
	alloc := vmem.arena_allocator(&arena)
	sym_opts := build_symbol_export_options(&lc.catalog, opts.content_dir, alloc)
	serr, sizes := docs_ir.export_site_dir(&lc.catalog, opts.site_dir, sym_opts)
	if len(serr.message) > 0 {
		report_load_error("export", &serr)
		docs_ir.load_error_destroy(&serr)
		return 1
	}
	defer free_export_sizes(sizes)
	print_largest_files(sizes)
	return 0
}

@(require_results)
cmd_check_examples :: proc(args: []string) -> int {
	opts, ok := parse_admin_args(args, .Check_Examples)
	if !ok {
		return 2
	}
	lc, loaded := load_validated_live(opts.content_dir, "check-examples")
	if !loaded {
		return 1
	}
	defer docs_ir.loaded_catalog_destroy(&lc)
	report, passed := check_ai_examples(&lc.catalog)
	defer delete(report)
	if !passed {
		fmt.eprint(report)
		return 1
	}
	fmt.print(report)
	return 0
}

print_docs_help :: proc() {
	fmt.println("usage: onaz docs [index|details|pkg|packages|search|llms.txt|llms-full.txt|validate|check-examples|export|codegen|symbol|symbols|check-symbols] [args...]")
	fmt.println("       onaz man is an alias for onaz docs")
	fmt.println("Read commands accept --content-dir <dir> to load live YAML instead of the embedded catalog.")
}

// run_docs dispatches docs/man subcommands and returns the exit code.
@(require_results)
run_docs :: proc(args: []string) -> int {
	if len(args) == 0 {
		return cmd_read_index(nil)
	}
	sub := args[0]
	rest := args[1:]
	switch sub {
	case "index":
		return cmd_read_index(rest)
	case "details":
		return cmd_read_details(rest)
	case "pkg", "packages":
		return cmd_read_pkg(rest)
	case "search":
		return cmd_read_search(rest)
	case "llms.txt":
		return cmd_read_llms(rest, false)
	case "llms-full.txt":
		return cmd_read_llms(rest, true)
	case "validate":
		return cmd_validate(rest)
	case "check-examples":
		return cmd_check_examples(rest)
	case "export":
		return cmd_export(rest)
	case "codegen":
		return cmd_codegen(rest)
	case "symbol":
		return cmd_symbol(rest)
	case "symbols":
		return cmd_symbols(rest)
	case "check-symbols":
		return cmd_check_symbols(rest)
	case "help", "--help", "-h":
		print_docs_help()
		return 0
	case:
		fmt.eprintfln("onaz: unknown docs command %s (try: onaz docs --help)", sub)
		return 2
	}
}
