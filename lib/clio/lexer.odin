// Zero-allocation POSIX/GNU argument lexer returning borrowed slices.
package clio

import "core:strings"

// Token_Kind identifies one lexer token. Value tokens are positional arguments.
Token_Kind :: enum u8 {
	Short,
	Long,
	Value,
	End,
}

// Token carries a borrowed slice of the current argv element.
Token :: struct {
	kind:      Token_Kind,
	text:      string,
	value:     string,
	has_value: bool,
}

// Lexer walks an argv slice without allocating. Zero-init is an empty lexer.
Lexer :: struct {
	args:           []string,
	index:          int,
	cluster:        string,
	cluster_next:   int,
	cluster_cur:    int,
	long_value:     string,
	long_has_value: bool,
	options_ended:  bool,
	last_kind:      Token_Kind,
}

// lexer_init returns a lexer over args (excluding the program name).
lexer_init :: proc(args: []string) -> Lexer {
	return Lexer{
		args = args,
		cluster_cur = -1,
	}
}

@(private)
is_digit_byte :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private)
is_negative_number :: proc(s: string) -> bool {
	if len(s) < 2 || s[0] != '-' {
		return false
	}
	i := 1
	digits := 0
	for i < len(s) && is_digit_byte(s[i]) {
		i += 1
		digits += 1
	}
	if i < len(s) && s[i] == '.' {
		i += 1
		for i < len(s) && is_digit_byte(s[i]) {
			i += 1
			digits += 1
		}
	}
	if digits == 0 {
		return false
	}
	if i < len(s) && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		if i < len(s) && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		exp_digits := 0
		for i < len(s) && is_digit_byte(s[i]) {
			i += 1
			exp_digits += 1
		}
		if exp_digits == 0 {
			return false
		}
	}
	return i == len(s)
}

// lexer_next returns the next token and whether one was produced.
lexer_next :: proc(l: ^Lexer) -> (Token, bool) {
	if l == nil {
		return Token{kind = .End}, false
	}
	for {
		l.long_has_value = false
		l.long_value = ""
		if len(l.cluster) > 0 && l.cluster_next < len(l.cluster) {
			pos := l.cluster_next
			l.cluster_cur = pos
			l.cluster_next = pos + 1
			l.last_kind = .Short
			return Token{kind = .Short, text = l.cluster[pos:pos + 1]}, true
		}
		l.cluster = ""
		l.cluster_next = 0
		l.cluster_cur = -1
		if l.index >= len(l.args) {
			l.last_kind = .End
			return Token{kind = .End}, false
		}
		arg := l.args[l.index]
		l.index += 1
		if l.options_ended || len(arg) == 0 || arg == "-" {
			l.last_kind = .Value
			return Token{kind = .Value, text = arg}, true
		}
		if arg == "--" {
			l.options_ended = true
			continue
		}
		if len(arg) >= 2 && arg[0] == '-' && arg[1] == '-' {
			body := arg[2:]
			eq := strings.index_byte(body, '=')
			if eq >= 0 {
				l.long_value = body[eq + 1:]
				l.long_has_value = true
				l.last_kind = .Long
				return Token{
					kind      = .Long,
					text      = body[:eq],
					value     = l.long_value,
					has_value = true,
				}, true
			}
			l.last_kind = .Long
			return Token{kind = .Long, text = body}, true
		}
		if len(arg) > 1 && arg[0] == '-' {
			if is_negative_number(arg) {
				l.last_kind = .Value
				return Token{kind = .Value, text = arg}, true
			}
			l.cluster = arg
			l.cluster_next = 1
			l.cluster_cur = -1
			continue
		}
		l.last_kind = .Value
		return Token{kind = .Value, text = arg}, true
	}
}

// lexer_take_value consumes the attached value or the next argv element.
lexer_take_value :: proc(l: ^Lexer) -> (string, bool) {
	if l == nil {
		return "", false
	}
	switch l.last_kind {
	case .Long:
		if l.long_has_value {
			value := l.long_value
			l.long_has_value = false
			l.long_value = ""
			l.last_kind = .End
			return value, true
		}
	case .Short:
		if len(l.cluster) > 0 && l.cluster_cur >= 0 {
			start := l.cluster_cur + 1
			if start < len(l.cluster) {
				rest := l.cluster[start:]
				l.cluster = ""
				l.cluster_next = 0
				l.cluster_cur = -1
				if len(rest) > 0 && rest[0] == '=' {
					rest = rest[1:]
				}
				l.last_kind = .End
				return rest, true
			}
		}
	case .Value, .End:
		return "", false
	}
	if l.index < len(l.args) {
		value := l.args[l.index]
		l.index += 1
		l.last_kind = .End
		return value, true
	}
	l.last_kind = .End
	return "", false
}
