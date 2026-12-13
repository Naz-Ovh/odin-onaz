// Command-line parsing for the Onaz playground launcher.
//
// Pure and allocation-free: arguments are taken literally (no shell is
// ever involved), so a component or snapshot path cannot inject
// commands. The component table here mirrors the inspector contract;
// main re-checks the chosen name with inspector.valid_component
// before opening anything.
package main

import "onaz:playground/host"

// DEFAULT_COMPONENT is shown when no component argument is given.
DEFAULT_COMPONENT :: "button"

// COMPONENTS lists every accepted component name, in help order.
COMPONENTS :: []string{
	"button",
	"checkbox",
	"text-field",
	"progress",
	"label",
	"scroll",
	"row",
	"column",
}

// Parse_Error is the complete failure vocabulary of parse_args.
Parse_Error :: enum {
	None,
	Missing_Snapshot_Path,
	Empty_Snapshot_Path,
	Duplicate_Snapshot,
	Unknown_Flag,
	Unknown_Component,
	Duplicate_Component,
	Invalid_Titlebar,
	Duplicate_Titlebar,
	Duplicate_Size_Mode,
}

// Options is the parsed command line.
Options :: struct {
	window:        host.Window_Options,
	component:     string, // DEFAULT_COMPONENT unless set
	component_set: bool,
	snapshot_path: string,
	want_snapshot: bool,
	help:          bool,
	list:          bool,
}

// is_valid_component_name reports whether name is a known component.
is_valid_component_name :: proc(name: string) -> bool {
	for c in COMPONENTS {
		if c == name {
			return true
		}
	}
	return false
}

// parse_args parses argv (without the program name) into Options.
// Accepted forms:
//
//	onaz-playground                       button window
//	onaz-playground <component>           that component
//	onaz-playground --snapshot PATH [component]
//	onaz-playground <component> --snapshot=PATH
//	onaz-playground --help | -h | help    usage, exit 0
//	onaz-playground --list | list         component names, exit 0
//	onaz-playground -- <component>        literal component
//
// --snapshot consumes the next argument literally as its path, even
// when it starts with '-'; use --snapshot=PATH for such paths. On
// error bad names the offending argument.
parse_args :: proc(args: []string) -> (opts: Options, err: Parse_Error, bad: string) {
	opts.component = DEFAULT_COMPONENT
	opts.window = {titlebar = .Custom, resizable = true}
	title_set, size_set := false, false
	i := 0
	for i < len(args) {
		arg := args[i]
		i += 1
		switch {
		case arg == "--help" || arg == "-h" || arg == "help":
			opts.help = true
		case arg == "--list" || arg == "--components" || arg == "list" || arg == "components":
			opts.list = true
		case arg == "--resizable" || arg == "--fixed-size":
			if size_set {
				return {}, .Duplicate_Size_Mode, arg
			}
			size_set = true
			opts.window.resizable = arg == "--resizable"
		case arg == "--titlebar" || (len(arg) >= len("--titlebar=") && arg[:len("--titlebar=")] == "--titlebar="):
			if title_set {
				return {}, .Duplicate_Titlebar, arg
			}
			title_set = true
			mode := ""
			if arg != "--titlebar" {
				mode = arg[len("--titlebar="):]
			} else if i < len(args) {
				mode = args[i]
				i += 1
			}
			switch mode {
			case "native":
				opts.window.titlebar = .Native
			case "custom":
				opts.window.titlebar = .Custom
			case:
				return {}, .Invalid_Titlebar, mode
			}
		case arg == "--snapshot":
			if opts.want_snapshot {
				return {}, .Duplicate_Snapshot, arg
			}
			if i >= len(args) {
				return {}, .Missing_Snapshot_Path, arg
			}
			opts.snapshot_path = args[i]
			i += 1
			opts.want_snapshot = true
			if len(opts.snapshot_path) == 0 {
				return {}, .Empty_Snapshot_Path, arg
			}
		case len(arg) > len("--snapshot=") && arg[:len("--snapshot=")] == "--snapshot=":
			if opts.want_snapshot {
				return {}, .Duplicate_Snapshot, arg
			}
			opts.snapshot_path = arg[len("--snapshot="):]
			opts.want_snapshot = true
		case arg == "--snapshot=":
			return {}, .Empty_Snapshot_Path, arg
		case arg == "--":
			if i >= len(args) {
				continue
			}
			name := args[i]
			i += 1
			if opts.component_set {
				return {}, .Duplicate_Component, name
			}
			if !is_valid_component_name(name) {
				return {}, .Unknown_Component, name
			}
			opts.component = name
			opts.component_set = true
		case len(arg) > 1 && arg[0] == '-':
			return {}, .Unknown_Flag, arg
		case true:
			if opts.component_set {
				return {}, .Duplicate_Component, arg
			}
			if !is_valid_component_name(arg) {
				return {}, .Unknown_Component, arg
			}
			opts.component = arg
			opts.component_set = true
		}
	}
	return opts, .None, ""
}

// COMPONENT_LIST_TEXT is the --list output: one name per line.
COMPONENT_LIST_TEXT :: "button (default)\n" +
	"checkbox\n" +
	"text-field\n" +
	"progress\n" +
	"label\n" +
	"scroll\n" +
	"row\n" +
	"column\n"

// HELP_TEXT is the --help output.
HELP_TEXT :: "Onaz Playground - standalone UI component inspector\n" +
	"\n" +
	"usage:\n" +
	"  onaz-playground [component] [--titlebar custom|native] [--resizable|--fixed-size]\n" +
	"  onaz-playground --snapshot <path> [component]\n" +
	"  onaz-playground <component> --snapshot=<path>\n" +
	"  onaz-playground --help | --list\n" +
	"\n" +
	"components (default: button):\n" +
	"  button  checkbox  text-field  progress\n" +
	"  label   scroll    row         column\n" +
	"\n" +
	"options:\n" +
	"  --titlebar <mode>  custom (default) or native with a custom fallback\n" +
	"  --resizable        allow resizing (default)\n" +
	"  --fixed-size       request a fixed 760 x 480 window\n" +
	"  --snapshot <path>  render one frame headlessly to <path> and exit\n" +
	"                     (.ppm by default, .bmp when the path ends in .bmp)\n" +
	"  --help, -h, help   show this help and exit\n" +
	"  --list, list       list component names and exit\n"
