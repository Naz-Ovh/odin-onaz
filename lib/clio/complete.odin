// Deterministic shell completion script generators for bash, zsh, fish, and PowerShell.
package clio

import "core:strings"

@(private)
write_sh_escaped :: proc(sb: ^strings.Builder, text: string) {
	for i in 0 ..< len(text) {
		c := text[i]
		if c == '\'' {
			strings.write_string(sb, `'\''`)
		} else {
			strings.write_byte(sb, c)
		}
	}
}

@(private)
write_sh_quoted :: proc(sb: ^strings.Builder, text: string) {
	strings.write_byte(sb, '\'')
	write_sh_escaped(sb, text)
	strings.write_byte(sb, '\'')
}

@(private)
write_fish_quoted :: proc(sb: ^strings.Builder, text: string) {
	strings.write_byte(sb, '\'')
	for i in 0 ..< len(text) {
		c := text[i]
		if c == '\'' || c == '\\' {
			strings.write_byte(sb, '\\')
		}
		strings.write_byte(sb, c)
	}
	strings.write_byte(sb, '\'')
}

@(private)
write_pwsh_escaped :: proc(sb: ^strings.Builder, text: string) {
	for i in 0 ..< len(text) {
		c := text[i]
		strings.write_byte(sb, c)
		if c == '\'' {
			strings.write_byte(sb, '\'')
		}
	}
}

@(private)
write_pwsh_quoted :: proc(sb: ^strings.Builder, text: string) {
	strings.write_byte(sb, '\'')
	write_pwsh_escaped(sb, text)
	strings.write_byte(sb, '\'')
}

@(private)
is_ident_byte :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

@(private)
write_ident :: proc(sb: ^strings.Builder, name: string) {
	strings.write_byte(sb, '_')
	for i in 0 ..< len(name) {
		c := name[i]
		if is_ident_byte(c) {
			strings.write_byte(sb, c)
		} else {
			strings.write_byte(sb, '_')
		}
	}
}

@(private)
write_comp_words :: proc(sb: ^strings.Builder, cmd: ^Command, include_subcommands: bool) {
	first := true
	for f in cmd.flags {
		if f.hidden {
			continue
		}
		if !first {
			strings.write_byte(sb, ' ')
		}
		first = false
		strings.write_string(sb, "--")
		strings.write_string(sb, f.name)
		if f.short != 0 {
			strings.write_string(sb, " -")
			strings.write_byte(sb, f.short)
		}
	}
	if include_subcommands {
		for sub in cmd.subcommands {
			if sub.hidden {
				continue
			}
			if !first {
				strings.write_byte(sb, ' ')
			}
			first = false
			strings.write_string(sb, sub.name)
		}
	}
}

@(private)
write_bash_case :: proc(sb: ^strings.Builder, cmd: ^Command) {
	for &sub in cmd.subcommands {
		if sub.hidden {
			continue
		}
		strings.write_string(sb, "        ")
		write_sh_quoted(sb, sub.name)
		strings.write_string(sb, ")\n            COMPREPLY=( $(compgen -W \"")
		write_comp_words(sb, &sub, true)
		strings.write_string(sb, "\" -- \"${cur}\") )\n            ;;\n")
	}
}

@(private)
write_bash_completion :: proc(sb: ^strings.Builder, cmd: ^Command) {
	strings.write_string(sb, "# bash completion for ")
	strings.write_string(sb, cmd.name)
	strings.write_string(sb, "\n")
	write_ident(sb, cmd.name)
	strings.write_string(sb, "_complete() {\n")
	strings.write_string(sb, "    local cur\n")
	strings.write_string(sb, "    COMPREPLY=()\n")
	strings.write_string(sb, "    cur=\"${COMP_WORDS[COMP_CWORD]}\"\n")
	strings.write_string(sb, "    case \"${COMP_WORDS[1]}\" in\n")
	strings.write_string(sb, "        \"\")\n            COMPREPLY=( $(compgen -W \"")
	write_comp_words(sb, cmd, true)
	strings.write_string(sb, "\" -- \"${cur}\") )\n            return 0\n            ;;\n")
	write_bash_case(sb, cmd)
	strings.write_string(sb, "        *)\n            COMPREPLY=( $(compgen -W \"")
	write_comp_words(sb, cmd, false)
	strings.write_string(sb, "\" -- \"${cur}\") )\n            ;;\n")
	strings.write_string(sb, "    esac\n}\n")
	strings.write_string(sb, "complete -F ")
	write_ident(sb, cmd.name)
	strings.write_string(sb, "_complete ")
	write_sh_quoted(sb, cmd.name)
	strings.write_byte(sb, '\n')
}

@(private)
write_zsh_option_line :: proc(sb: ^strings.Builder, f: ^Flag) {
	if len(f.help) == 0 && !flag_takes_value(f) {
		if f.short != 0 {
			strings.write_string(sb, "        '")
			strings.write_byte(sb, '-')
			strings.write_byte(sb, f.short)
			strings.write_string(sb, "' \\\n")
		}
		strings.write_string(sb, "        '--")
		write_sh_escaped(sb, f.name)
		strings.write_string(sb, "' \\\n")
		return
	}
	if f.short != 0 {
		strings.write_string(sb, "        '")
		strings.write_byte(sb, '-')
		strings.write_byte(sb, f.short)
		strings.write_byte(sb, '[')
		write_sh_escaped(sb, f.help)
		strings.write_byte(sb, ']')
		if flag_takes_value(f) {
			strings.write_byte(sb, ':')
			write_sh_escaped(sb, flag_value_name(f))
			strings.write_string(sb, ":'")
		} else {
			strings.write_byte(sb, '\'')
		}
		strings.write_string(sb, " \\\n")
	}
	strings.write_string(sb, "        '--")
	write_sh_escaped(sb, f.name)
	strings.write_byte(sb, '[')
	write_sh_escaped(sb, f.help)
	strings.write_byte(sb, ']')
	if flag_takes_value(f) {
		strings.write_byte(sb, ':')
		write_sh_escaped(sb, flag_value_name(f))
		strings.write_string(sb, ":'")
	} else {
		strings.write_byte(sb, '\'')
	}
	strings.write_string(sb, " \\\n")
}

@(private)
write_zsh_completion :: proc(sb: ^strings.Builder, cmd: ^Command) {
	strings.write_string(sb, "#compdef ")
	strings.write_string(sb, cmd.name)
	strings.write_byte(sb, '\n')
	write_ident(sb, cmd.name)
	strings.write_string(sb, "() {\n")
	if len(cmd.subcommands) > 0 {
		strings.write_string(sb, "    local -a commands\n    commands=(\n")
		for sub in cmd.subcommands {
			if sub.hidden {
				continue
			}
			strings.write_string(sb, "        '")
			write_sh_escaped(sb, sub.name)
			strings.write_byte(sb, ':')
			write_sh_escaped(sb, sub.about)
			strings.write_string(sb, "'\n")
		}
		strings.write_string(sb, "    )\n")
	}
	strings.write_string(sb, "    _arguments -C \\\n")
	strings.write_string(sb, "        '-h[Show help]' \\\n")
	strings.write_string(sb, "        '--help[Show help]' \\\n")
	if len(cmd.version) > 0 {
		strings.write_string(sb, "        '-V[Show version]' \\\n")
		strings.write_string(sb, "        '--version[Show version]' \\\n")
	}
	for &f in cmd.flags {
		if f.hidden {
			continue
		}
		write_zsh_option_line(sb, &f)
	}
	if len(cmd.subcommands) > 0 {
		strings.write_string(sb, "        '1:command:->cmd' \\\n")
		strings.write_string(sb, "        '*::arg:->args'\n")
		strings.write_string(sb, "    case \"$state\" in\n        cmd)\n            _describe 'command' commands\n            ;;\n    esac\n")
	} else {
		strings.write_string(sb, "        '*:argument:'\n")
	}
	strings.write_string(sb, "}\ncompdef ")
	write_ident(sb, cmd.name)
	strings.write_byte(sb, ' ')
	write_sh_quoted(sb, cmd.name)
	strings.write_byte(sb, '\n')
}

@(private)
write_fish_flag_lines :: proc(sb: ^strings.Builder, cmd: ^Command) {
	strings.write_string(sb, "complete -c ")
	write_fish_quoted(sb, cmd.name)
	strings.write_string(sb, " -f\n")
	for &f in cmd.flags {
		if f.hidden {
			continue
		}
		strings.write_string(sb, "complete -c ")
		write_fish_quoted(sb, cmd.name)
		strings.write_string(sb, " -l ")
		strings.write_string(sb, f.name)
		if f.short != 0 {
			strings.write_string(sb, " -s ")
			strings.write_byte(sb, f.short)
		}
		if flag_takes_value(&f) {
			strings.write_string(sb, " -r")
		}
		if len(f.help) > 0 {
			strings.write_string(sb, " -d ")
			write_fish_quoted(sb, f.help)
		}
		strings.write_byte(sb, '\n')
	}
}

@(private)
write_fish_completion :: proc(sb: ^strings.Builder, cmd: ^Command) {
	strings.write_string(sb, "# fish completion for ")
	strings.write_string(sb, cmd.name)
	strings.write_byte(sb, '\n')
	write_fish_flag_lines(sb, cmd)
	for sub in cmd.subcommands {
		if sub.hidden {
			continue
		}
		strings.write_string(sb, "complete -c ")
		write_fish_quoted(sb, cmd.name)
		strings.write_string(sb, " -n __fish_use_subcommand -a ")
		strings.write_string(sb, sub.name)
		if len(sub.about) > 0 {
			strings.write_string(sb, " -d ")
			write_fish_quoted(sb, sub.about)
		}
		strings.write_byte(sb, '\n')
	}
}

@(private)
write_pwsh_completion :: proc(sb: ^strings.Builder, cmd: ^Command) {
	strings.write_string(sb, "Register-ArgumentCompleter -Native -CommandName ")
	write_pwsh_quoted(sb, cmd.name)
	strings.write_string(sb, " -ScriptBlock {\n    param($wordToComplete, $commandAst, $cursorPosition)\n    $completions = @(\n")
	for &f in cmd.flags {
		if f.hidden {
			continue
		}
		strings.write_string(sb, "        '--")
		write_pwsh_escaped(sb, f.name)
		strings.write_string(sb, "'\n")
		if f.short != 0 {
			strings.write_string(sb, "        '")
			strings.write_byte(sb, '-')
			strings.write_byte(sb, f.short)
			strings.write_string(sb, "'\n")
		}
	}
	for sub in cmd.subcommands {
		if sub.hidden {
			continue
		}
		strings.write_string(sb, "        ")
		write_pwsh_quoted(sb, sub.name)
		strings.write_byte(sb, '\n')
	}
	strings.write_string(sb, "    )\n    $completions | Where-Object { $_ -like \"$wordToComplete*\" } | ForEach-Object {\n        [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)\n    }\n}\n")
}

// write_completions writes a deterministic completion script for the requested shell.
write_completions :: proc(sb: ^strings.Builder, cmd: ^Command, shell: Shell) {
	if sb == nil || cmd == nil {
		return
	}
	switch shell {
	case .Bash:
		write_bash_completion(sb, cmd)
	case .Zsh:
		write_zsh_completion(sb, cmd)
	case .Fish:
		write_fish_completion(sb, cmd)
	case .PowerShell:
		write_pwsh_completion(sb, cmd)
	}
}
