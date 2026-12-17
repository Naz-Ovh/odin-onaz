// Deterministic aligned help formatter writing into a caller strings.Builder.
package clio

import "core:strings"

@(private)
write_repeat_byte :: proc(sb: ^strings.Builder, b: byte, count: int) {
	for _ in 0 ..< count {
		strings.write_byte(sb, b)
	}
}

@(private)
write_flag_label :: proc(sb: ^strings.Builder, f: ^Flag) {
	if f.short != 0 {
		strings.write_byte(sb, '-')
		strings.write_byte(sb, f.short)
		strings.write_string(sb, ", ")
	} else {
		strings.write_string(sb, "    ")
	}
	strings.write_string(sb, "--")
	strings.write_string(sb, f.name)
	if flag_takes_value(f) {
		strings.write_string(sb, " <")
		strings.write_string(sb, flag_value_name(f))
		strings.write_byte(sb, '>')
		if f.multiple {
			strings.write_string(sb, "...")
		}
	}
}

@(private)
flag_label_width :: proc(f: ^Flag) -> int {
	width := 4 + 2 + len(f.name)
	if flag_takes_value(f) {
		width += 3 + len(flag_value_name(f))
		if f.multiple {
			width += 3
		}
	}
	return width
}

@(private)
positional_label_width :: proc(p: ^Positional) -> int {
	width := len(positional_value_name(p)) + 2
	if p.multiple {
		width += 3
	}
	return width
}

@(private)
write_positional_label :: proc(sb: ^strings.Builder, p: ^Positional) {
	if p.required {
		strings.write_byte(sb, '<')
	} else {
		strings.write_byte(sb, '[')
	}
	strings.write_string(sb, positional_value_name(p))
	if p.required {
		strings.write_byte(sb, '>')
	} else {
		strings.write_byte(sb, ']')
	}
	if p.multiple {
		strings.write_string(sb, "...")
	}
}

@(private)
write_flag_annotations :: proc(sb: ^strings.Builder, f: ^Flag, wrote: ^bool) {
	if len(f.default_value) > 0 {
		if wrote^ {
			strings.write_byte(sb, ' ')
		}
		strings.write_string(sb, "[default: ")
		strings.write_string(sb, f.default_value)
		strings.write_byte(sb, ']')
		wrote^ = true
	}
	if len(f.env) > 0 {
		if wrote^ {
			strings.write_byte(sb, ' ')
		}
		strings.write_string(sb, "[env: ")
		strings.write_string(sb, f.env)
		strings.write_byte(sb, ']')
		wrote^ = true
	}
	if len(f.choices) > 0 {
		if wrote^ {
			strings.write_byte(sb, ' ')
		}
		strings.write_string(sb, "[choices: ")
		for c, i in f.choices {
			if i > 0 {
				strings.write_string(sb, ", ")
			}
			strings.write_string(sb, c)
		}
		strings.write_byte(sb, ']')
		wrote^ = true
	}
}

@(private)
write_positional_annotations :: proc(sb: ^strings.Builder, p: ^Positional, wrote: ^bool) {
	if len(p.default_value) > 0 {
		if wrote^ {
			strings.write_byte(sb, ' ')
		}
		strings.write_string(sb, "[default: ")
		strings.write_string(sb, p.default_value)
		strings.write_byte(sb, ']')
		wrote^ = true
	}
	if len(p.choices) > 0 {
		if wrote^ {
			strings.write_byte(sb, ' ')
		}
		strings.write_string(sb, "[choices: ")
		for c, i in p.choices {
			if i > 0 {
				strings.write_string(sb, ", ")
			}
			strings.write_string(sb, c)
		}
		strings.write_byte(sb, ']')
	}
}

@(private)
write_usage_line :: proc(sb: ^strings.Builder, cmd: ^Command, path: []string) {
	strings.write_string(sb, "Usage: ")
	if len(path) > 0 {
		for part, i in path {
			if i > 0 {
				strings.write_byte(sb, ' ')
			}
			strings.write_string(sb, part)
		}
	} else {
		strings.write_string(sb, cmd.name)
	}
	has_flag := false
	for f in cmd.flags {
		if !f.hidden {
			has_flag = true
		}
	}
	if has_flag {
		strings.write_string(sb, " [OPTIONS]")
	}
	if len(cmd.subcommands) > 0 {
		if cmd.subcommand_required {
			strings.write_string(sb, " <SUBCOMMAND>")
		} else {
			strings.write_string(sb, " [SUBCOMMAND]")
		}
	}
	for &p in cmd.positionals {
		if p.hidden {
			continue
		}
		strings.write_byte(sb, ' ')
		write_positional_label(sb, &p)
	}
	strings.write_byte(sb, '\n')
}

@(private)
write_options_section :: proc(sb: ^strings.Builder, cmd: ^Command) {
	strings.write_string(sb, "\nOptions:\n")
	width := len("-h, --help")
	if len(cmd.version) > 0 && len("-V, --version") > width {
		width = len("-V, --version")
	}
	for &f in cmd.flags {
		if f.hidden {
			continue
		}
		w := flag_label_width(&f)
		if w > width {
			width = w
		}
	}
	strings.write_string(sb, "  -h, --help")
	write_repeat_byte(sb, ' ', width - len("-h, --help") + 2)
	strings.write_string(sb, "Show help\n")
	if len(cmd.version) > 0 {
		strings.write_string(sb, "  -V, --version")
		write_repeat_byte(sb, ' ', width - len("-V, --version") + 2)
		strings.write_string(sb, "Show version\n")
	}
	for &f in cmd.flags {
		if f.hidden {
			continue
		}
		strings.write_string(sb, "  ")
		write_flag_label(sb, &f)
		w := flag_label_width(&f)
		write_repeat_byte(sb, ' ', width - w + 2)
		wrote := false
		if len(f.help) > 0 {
			strings.write_string(sb, f.help)
			wrote = true
		}
		write_flag_annotations(sb, &f, &wrote)
		strings.write_byte(sb, '\n')
	}
}

@(private)
write_arguments_section :: proc(sb: ^strings.Builder, cmd: ^Command) {
	has_visible := false
	for p in cmd.positionals {
		if !p.hidden {
			has_visible = true
		}
	}
	if !has_visible {
		return
	}
	strings.write_string(sb, "\nArguments:\n")
	width := 0
	for &p in cmd.positionals {
		if p.hidden {
			continue
		}
		w := positional_label_width(&p)
		if w > width {
			width = w
		}
	}
	for &p in cmd.positionals {
		if p.hidden {
			continue
		}
		strings.write_string(sb, "  ")
		write_positional_label(sb, &p)
		write_repeat_byte(sb, ' ', width - positional_label_width(&p) + 2)
		wrote := false
		if len(p.help) > 0 {
			strings.write_string(sb, p.help)
			wrote = true
		}
		write_positional_annotations(sb, &p, &wrote)
		strings.write_byte(sb, '\n')
	}
}

@(private)
write_commands_section :: proc(sb: ^strings.Builder, cmd: ^Command) {
	has_visible := false
	width := 0
	for sub in cmd.subcommands {
		if sub.hidden {
			continue
		}
		has_visible = true
		if len(sub.name) > width {
			width = len(sub.name)
		}
	}
	if !has_visible {
		return
	}
	strings.write_string(sb, "\nCommands:\n")
	for sub in cmd.subcommands {
		if sub.hidden {
			continue
		}
		strings.write_string(sb, "  ")
		strings.write_string(sb, sub.name)
		write_repeat_byte(sb, ' ', width - len(sub.name) + 2)
		if len(sub.about) > 0 {
			strings.write_string(sb, sub.about)
		}
		strings.write_byte(sb, '\n')
	}
}

// write_help writes aligned help text for cmd. path overrides the display path.
write_help :: proc(sb: ^strings.Builder, cmd: ^Command, path: []string = nil) {
	if sb == nil || cmd == nil {
		return
	}
	strings.write_string(sb, cmd.name)
	if len(cmd.version) > 0 {
		strings.write_byte(sb, ' ')
		strings.write_string(sb, cmd.version)
	}
	if len(cmd.about) > 0 {
		strings.write_string(sb, " - ")
		strings.write_string(sb, cmd.about)
	}
	strings.write_string(sb, "\n\n")
	write_usage_line(sb, cmd, path)
	write_options_section(sb, cmd)
	write_arguments_section(sb, cmd)
	write_commands_section(sb, cmd)
}
