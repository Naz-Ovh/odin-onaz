package main

import "core:strings"
import "core:testing"
import "onaz:playground/inspector"

@(test)
test_parse_no_args_defaults_button :: proc(t: ^testing.T) {
	opts, err, _ := parse_args(nil)
	testing.expect(t, err == .None)
	testing.expect(t, opts.component == "button")
	testing.expect(t, !opts.want_snapshot)
	testing.expect(t, !opts.help && !opts.list)
	testing.expect(t, opts.window.titlebar == .Custom && opts.window.resizable)
}

@(test)
test_parse_every_component :: proc(t: ^testing.T) {
	for name in inspector.component_names {
		opts, err, _ := parse_args([]string{name})
		testing.expect(t, err == .None, name)
		testing.expect(t, opts.component == name, name)
	}
}

@(test)
test_parse_unknown_component_refused :: proc(t: ^testing.T) {
	_, err, bad := parse_args([]string{"bogus"})
	testing.expect(t, err == .Unknown_Component)
	testing.expect(t, bad == "bogus")
	testing.expect(t, !inspector.valid_component("bogus"))
	testing.expect(t, inspector.valid_component("button"))
}

@(test)
test_parse_snapshot_forms :: proc(t: ^testing.T) {
	a, ea, _ := parse_args([]string{"--snapshot", "/tmp/a.ppm", "label"})
	testing.expect(t, ea == .None)
	testing.expect(t, a.want_snapshot && a.snapshot_path == "/tmp/a.ppm")
	testing.expect(t, a.component == "label")
	b, eb, _ := parse_args([]string{"checkbox", "--snapshot=/tmp/b.bmp"})
	testing.expect(t, eb == .None)
	testing.expect(t, b.want_snapshot && b.snapshot_path == "/tmp/b.bmp")
	testing.expect(t, b.component == "checkbox")
	c, ec, _ := parse_args([]string{"--snapshot", "/tmp/c.ppm"})
	testing.expect(t, ec == .None && c.component == "button")
}

@(test)
test_parse_snapshot_errors :: proc(t: ^testing.T) {
	_, e1, _ := parse_args([]string{"--snapshot"})
	testing.expect(t, e1 == .Missing_Snapshot_Path)
	_, e2, _ := parse_args([]string{"--snapshot="})
	testing.expect(t, e2 == .Empty_Snapshot_Path)
	_, e3, _ := parse_args([]string{"--snapshot", ""})
	testing.expect(t, e3 == .Empty_Snapshot_Path)
	_, e4, _ := parse_args([]string{"--snapshot", "/tmp/a.ppm", "--snapshot=/tmp/b.ppm"})
	testing.expect(t, e4 == .Duplicate_Snapshot)
}

@(test)
test_parse_flags_and_duplicates :: proc(t: ^testing.T) {
	h, eh, _ := parse_args([]string{"--help"})
	testing.expect(t, eh == .None && h.help)
	h2, eh2, _ := parse_args([]string{"-h"})
	testing.expect(t, eh2 == .None && h2.help)
	l, el, _ := parse_args([]string{"--list"})
	testing.expect(t, el == .None && l.list)
	_, ef, bad := parse_args([]string{"--bogus"})
	testing.expect(t, ef == .Unknown_Flag && bad == "--bogus")
	_, ed, _ := parse_args([]string{"button", "label"})
	testing.expect(t, ed == .Duplicate_Component)
	d, edd, _ := parse_args([]string{"--", "text-field"})
	testing.expect(t, edd == .None && d.component == "text-field")
}

@(test)
test_help_lists_new_components_and_flags :: proc(t: ^testing.T) {
	new_names := [6]string{"toggle", "radio", "slider", "separator", "context-menu", "tooltip"}
	for name in new_names {
		testing.expect(t, strings.contains(HELP_TEXT, name), "help lists new component")
		opts, err, _ := parse_args([]string{name, "--titlebar", "native", "--fixed-size"})
		testing.expect(t, err == .None && opts.component == name, "new component with flags")
		testing.expect(t, opts.window.titlebar == .Native && !opts.window.resizable, "flags land with new component")
		snap, serr, _ := parse_args([]string{"--snapshot=/tmp/shot.ppm", name})
		testing.expect(t, serr == .None && snap.component == name && snap.want_snapshot, "new component with snapshot flag")
	}
}

@(test)
test_window_options :: proc(t: ^testing.T) {
	a, ea, _ := parse_args([]string{"text-field", "--titlebar", "native", "--fixed-size"})
	testing.expect(t, ea == .None && a.window.titlebar == .Native && !a.window.resizable)
	b, eb, _ := parse_args([]string{"--titlebar=custom", "--resizable", "scroll"})
	testing.expect(t, eb == .None && b.window.titlebar == .Custom && b.window.resizable)
	_, duplicate, _ := parse_args([]string{"--resizable", "--fixed-size"})
	testing.expect(t, duplicate == .Duplicate_Size_Mode)
	_, ambiguous, _ := parse_args([]string{"--titlebar=native", "--titlebar", "custom"})
	testing.expect(t, ambiguous == .Duplicate_Titlebar)
	_, missing, _ := parse_args([]string{"--titlebar"})
	testing.expect(t, missing == .Invalid_Titlebar)
	_, invalid, _ := parse_args([]string{"--titlebar=other"})
	testing.expect(t, invalid == .Invalid_Titlebar)
}

@(test)
test_button_group_component :: proc(t: ^testing.T) {
	testing.expect(t, inspector.COMPONENT_COUNT == 40, "40 playground components")
	testing.expect(t, inspector.valid_component("button-group"), "button-group valid")
	testing.expect(t, strings.contains(HELP_TEXT, "button-group"), "help lists button-group")
	opts, err, _ := parse_args([]string{"button-group"})
	testing.expect(t, err == .None && opts.component == "button-group", "button-group parses")
	flagged, ferr, _ := parse_args([]string{"button-group", "--titlebar", "native", "--fixed-size"})
	testing.expect(t, ferr == .None && flagged.component == "button-group", "button-group with flags")
	testing.expect(t, flagged.window.titlebar == .Native && !flagged.window.resizable, "flags land with button-group")
	snap, serr, _ := parse_args([]string{"--snapshot=/tmp/shot.ppm", "button-group"})
	testing.expect(t, serr == .None && snap.component == "button-group" && snap.want_snapshot, "button-group with snapshot flag")
	comp, ok := inspector.component_from_name("button-group")
	testing.expect(t, ok && comp == .Button_Group, "button-group maps to Button_Group")
}

@(test)
test_wave2_components :: proc(t: ^testing.T) {
	new_names := [8]string{"container", "card", "group-box", "grid", "tabs", "split-pane", "icon-button", "image"}
	for name in new_names {
		testing.expect(t, strings.contains(HELP_TEXT, name), "help lists wave-2 component")
		opts, err, _ := parse_args([]string{name})
		testing.expect(t, err == .None && opts.component == name, "wave-2 component parses")
		flagged, ferr, _ := parse_args([]string{name, "--titlebar", "native", "--fixed-size"})
		testing.expect(t, ferr == .None && flagged.component == name, "wave-2 component with flags")
		testing.expect(t, flagged.window.titlebar == .Native && !flagged.window.resizable, "flags land with wave-2 component")
		snap, serr, _ := parse_args([]string{"--snapshot=/tmp/shot.ppm", name})
		testing.expect(t, serr == .None && snap.component == name && snap.want_snapshot, "wave-2 component with snapshot flag")
	}
	comp, ok := inspector.component_from_name("container")
	testing.expect(t, ok && comp == .Container, "container maps to Container")
	comp2, ok2 := inspector.component_from_name("icon-button")
	testing.expect(t, ok2 && comp2 == .Icon_Button, "icon-button maps to Icon_Button")
}

@(test)
test_polish_components :: proc(t: ^testing.T) {
	new_names := [3]string{"center", "stack", "toast"}
	for name in new_names {
		testing.expect(t, strings.contains(HELP_TEXT, name), "help lists polish component")
		opts, err, _ := parse_args([]string{name})
		testing.expect(t, err == .None && opts.component == name, "polish component parses")
		flagged, ferr, _ := parse_args([]string{name, "--titlebar", "native", "--fixed-size"})
		testing.expect(t, ferr == .None && flagged.component == name, "polish component with flags")
		testing.expect(t, flagged.window.titlebar == .Native && !flagged.window.resizable, "flags land with polish component")
		snap, serr, _ := parse_args([]string{"--snapshot=/tmp/shot.ppm", name})
		testing.expect(t, serr == .None && snap.component == name && snap.want_snapshot, "polish component with snapshot flag")
	}
	comp, ok := inspector.component_from_name("center")
	testing.expect(t, ok && comp == .Center, "center maps to Center")
	comp2, ok2 := inspector.component_from_name("stack")
	testing.expect(t, ok2 && comp2 == .Stack, "stack maps to Stack")
	comp3, ok3 := inspector.component_from_name("toast")
	testing.expect(t, ok3 && comp3 == .Toast, "toast maps to Toast")
}

@(test)
test_data_components :: proc(t: ^testing.T) {
	new_names := [3]string{"list", "table", "dialog"}
	for name in new_names {
		testing.expect(t, strings.contains(HELP_TEXT, name), "help lists data component")
		opts, err, _ := parse_args([]string{name})
		testing.expect(t, err == .None && opts.component == name, "data component parses")
		flagged, ferr, _ := parse_args([]string{name, "--titlebar", "native", "--fixed-size"})
		testing.expect(t, ferr == .None && flagged.component == name, "data component with flags")
		testing.expect(t, flagged.window.titlebar == .Native && !flagged.window.resizable, "flags land with data component")
		snap, serr, _ := parse_args([]string{"--snapshot=/tmp/shot.ppm", name})
		testing.expect(t, serr == .None && snap.component == name && snap.want_snapshot, "data component with snapshot flag")
	}
	comp, ok := inspector.component_from_name("list")
	testing.expect(t, ok && comp == .List, "list maps to List")
	comp2, ok2 := inspector.component_from_name("table")
	testing.expect(t, ok2 && comp2 == .Table, "table maps to Table")
	comp3, ok3 := inspector.component_from_name("dialog")
	testing.expect(t, ok3 && comp3 == .Dialog, "dialog maps to Dialog")
}

@(test)
test_wave3_components :: proc(t: ^testing.T) {
	new_names := [4]string{"spinner", "file-picker", "text-area", "color-picker"}
	for name in new_names {
		testing.expect(t, strings.contains(HELP_TEXT, name), "help lists wave-3 component")
		opts, err, _ := parse_args([]string{name})
		testing.expect(t, err == .None && opts.component == name, "wave-3 component parses")
		flagged, ferr, _ := parse_args([]string{name, "--titlebar", "native", "--fixed-size"})
		testing.expect(t, ferr == .None && flagged.component == name, "wave-3 component with flags")
		testing.expect(t, flagged.window.titlebar == .Native && !flagged.window.resizable, "flags land with wave-3 component")
		snap, serr, _ := parse_args([]string{"--snapshot=/tmp/shot.ppm", name})
		testing.expect(t, serr == .None && snap.component == name && snap.want_snapshot, "wave-3 component with snapshot flag")
	}
	comp, ok := inspector.component_from_name("spinner")
	testing.expect(t, ok && comp == .Spinner, "spinner maps to Spinner")
	comp2, ok2 := inspector.component_from_name("color-picker")
	testing.expect(t, ok2 && comp2 == .Color_Picker, "color-picker maps to Color_Picker")
}
@(test)
test_snapshot_scale_flag :: proc(t: ^testing.T) {
	testing.expect(t, strings.contains(HELP_TEXT, "--scale"), "help lists --scale")
	opts, err, _ := parse_args([]string{"refresh", "--snapshot=/tmp/shot.ppm", "--scale", "120"})
	testing.expect(t, err == .None && opts.scale_permille == 1200, "scale percent parses to permille")
	eq_opts, eerr, _ := parse_args([]string{"--dark", "--scale=100"})
	testing.expect(t, eerr == .None && eq_opts.scale_permille == 1000, "scale= form parses")
	_, berr, _ := parse_args([]string{"--scale", "12x"})
	testing.expect(t, berr == .Invalid_Scale, "non-digit scale rejected")
	_, rerr, _ := parse_args([]string{"--scale", "10"})
	testing.expect(t, rerr == .Invalid_Scale, "out-of-range scale rejected")
	_, derr, _ := parse_args([]string{"--scale=110", "--scale=120"})
	testing.expect(t, derr == .Duplicate_Scale, "scale given twice rejected")
}
