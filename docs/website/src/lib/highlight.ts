import { escapeHtml } from './inline';

type TokenKind =
	| 'kw'
	| 'type'
	| 'str'
	| 'num'
	| 'com'
	| 'fn'
	| 'key'
	| 'op'
	| 'punc'
	| 'bool'
	| 'attr'
	| 'var'
	| 'plain';

type WordClassifier = (text: string, code: string, end: number) => TokenKind;

interface Rule {
	pattern: string;
	kind: TokenKind | WordClassifier;
}

export type Language = 'odin' | 'yaml' | 'toml' | 'json' | 'sql' | 'bash' | 'pwsh' | 'text';

function span(kind: TokenKind, text: string): string {
	return `<span class="tok-${kind}">${escapeHtml(text)}</span>`;
}

function nextNonSpace(code: string, end: number): string {
	let i = end;
	while (i < code.length && /\s/.test(code[i])) i += 1;
	return code[i] ?? '';
}

function tokenize(code: string, rules: Rule[]): string {
	if (!code) return '';
	const regex = new RegExp(rules.map((rule) => `(${rule.pattern})`).join('|'), 'y');
	let output = '';
	let plainStart = 0;
	let i = 0;
	while (i < code.length) {
		regex.lastIndex = i;
		const match = regex.exec(code);
		if (!match || match[0].length === 0) {
			i += 1;
			continue;
		}
		let group = -1;
		for (let g = 1; g < match.length; g += 1) {
			if (match[g] !== undefined) {
				group = g - 1;
				break;
			}
		}
		if (group < 0 || group >= rules.length) {
			i += match[0].length;
			continue;
		}
		if (plainStart < i) output += escapeHtml(code.slice(plainStart, i));
		const text = match[0];
		const rule = rules[group];
		const kind = typeof rule.kind === 'function' ? rule.kind(text, code, i + text.length) : rule.kind;
		output += kind === 'plain' ? escapeHtml(text) : span(kind, text);
		i += text.length;
		plainStart = i;
	}
	if (plainStart < code.length) output += escapeHtml(code.slice(plainStart));
	return output;
}

/* ---------- Odin ---------- */

const ODIN_KEYWORDS = new Set([
	'package', 'import', 'foreign', 'using', 'struct', 'union', 'enum', 'bit_set', 'bit_field',
	'map', 'matrix', 'dynamic', 'fixed', 'raw', 'distinct', 'proc', 'in', 'out', 'or_else',
	'or_return', 'or_break', 'or_continue', 'if', 'else', 'for', 'switch', 'case', 'when',
	'break', 'continue', 'fallthrough', 'defer', 'return', 'cast', 'transmute', 'auto_cast',
	'context', 'where', 'do', 'not_in', 'range',
]);

const ODIN_TYPES = new Set([
	'int', 'uint', 'uintptr', 'i8', 'i16', 'i32', 'i64', 'i128', 'i256', 'u8', 'u16', 'u32',
	'u64', 'u128', 'u256', 'f16', 'f32', 'f64', 'f128', 'bool', 'b8', 'b16', 'b32', 'b64',
	'byte', 'rune', 'string', 'cstring', 'any', 'typeid', 'rawptr', 'complex', 'quaternion',
	'ucomplex', 'string16', 'string32', 'cstring16',
]);

function classifyOdin(text: string, code: string, end: number): TokenKind {
	if (ODIN_KEYWORDS.has(text)) return 'kw';
	if (text === 'true' || text === 'false' || text === 'nil') return 'bool';
	if (ODIN_TYPES.has(text)) return 'type';
	if (/^[A-Z]/.test(text)) return 'type';
	const next = nextNonSpace(code, end);
	if (next === '(') return 'fn';
	if (/^\s*::/.test(code.slice(end))) return 'fn';
	return 'plain';
}

const ODIN_RULES: Rule[] = [
	{ pattern: /\/\/[^\n]*|\/\*[\s\S]*?\*\//.source, kind: 'com' },
	{ pattern: /`[^`]*`|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'/.source, kind: 'str' },
	{ pattern: /@(?:[A-Za-z_][A-Za-z0-9_]*|\([^)\n]*\))/.source, kind: 'attr' },
	{ pattern: /#[A-Za-z_+][A-Za-z0-9_+]*/.source, kind: 'kw' },
	{
		pattern: /\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)/.source,
		kind: 'num',
	},
	{ pattern: /[A-Za-z_][A-Za-z0-9_]*/.source, kind: classifyOdin },
	{ pattern: /[+\-*\/%=!<>&|^~:]+/.source, kind: 'op' },
	{ pattern: /[(){}\[\],.;]/.source, kind: 'punc' },
];

/* ---------- JSON ---------- */

function classifyJsonString(text: string, code: string, end: number): TokenKind {
	return nextNonSpace(code, end) === ':' ? 'key' : 'str';
}

function classifyJsonWord(text: string): TokenKind {
	return text === 'true' || text === 'false' || text === 'null' ? 'bool' : 'plain';
}

const JSON_RULES: Rule[] = [
	{ pattern: /"(?:\\.|[^"\\\n])*"/.source, kind: classifyJsonString },
	{ pattern: /-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/.source, kind: 'num' },
	{ pattern: /[A-Za-z_][A-Za-z0-9_]*/.source, kind: classifyJsonWord },
	{ pattern: /[{}\[\],:]/.source, kind: 'punc' },
];

/* ---------- YAML ---------- */

const YAML_INLINE_RULES: Rule[] = [
	{ pattern: /#[^\n]*/.source, kind: 'com' },
	{ pattern: /"(?:\\.|[^"\\])*"|'(?:''|[^'])*'/.source, kind: 'str' },
	{ pattern: /(?:[&*][A-Za-z0-9_-]+|![A-Za-z0-9_!./-]+)/.source, kind: 'attr' },
	{ pattern: /-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b/.source, kind: 'num' },
	{
		pattern: /[A-Za-z_][A-Za-z0-9_-]*/.source,
		kind: (text) => (/^(?:true|false|null|yes|no|on|off)$/i.test(text) ? 'bool' : 'plain'),
	},
	{ pattern: /[{}\[\],:]/.source, kind: 'punc' },
];

function highlightYamlLine(line: string): string {
	const indentMatch = /^[ \t]*/.exec(line);
	const indent = indentMatch ? indentMatch[0] : '';
	let rest = line.slice(indent.length);
	let out = escapeHtml(indent);
	if (!rest) return out;
	if (/^#/.test(rest)) return out + span('com', rest);
	if (/^(?:---|\.\.\.)[ \t]*(?:#.*)?$/.test(rest)) return out + span('punc', rest);
	while (/^-(?:[ \t]|$)/.test(rest)) {
		out += span('punc', '-');
		const after = rest.slice(1);
		const wsMatch = /^[ \t]*/.exec(after);
		const ws = wsMatch ? wsMatch[0] : '';
		out += escapeHtml(ws);
		rest = after.slice(ws.length);
		if (!rest) return out;
		if (/^#/.test(rest)) return out + span('com', rest);
	}
	const keyMatch = /^((?:"(?:\\.|[^"\\])*"|'(?:''|[^'])*')|(?:[^\s:#'"\[\]{},][^:#]*?))([ \t]*:)(?=[ \t]|$)(.*)$/.exec(rest);
	if (keyMatch) {
		out += span('key', keyMatch[1]);
		out += span('punc', keyMatch[2]);
		out += tokenize(keyMatch[3], YAML_INLINE_RULES);
		return out;
	}
	out += tokenize(rest, YAML_INLINE_RULES);
	return out;
}

function highlightYaml(code: string): string {
	return code.split('\n').map(highlightYamlLine).join('\n');
}

/* ---------- TOML ---------- */

const TOML_VALUE_RULES: Rule[] = [
	{ pattern: /#[^\n]*/.source, kind: 'com' },
	{ pattern: /"(?:\\.|[^"\\])*"|'[^']*'/.source, kind: 'str' },
	{ pattern: /\b\d{4}-\d{2}-\d{2}(?:[Tt ][0-9:.+\-Zz]+)?\b/.source, kind: 'attr' },
	{ pattern: /-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b/.source, kind: 'num' },
	{
		pattern: /[A-Za-z_][A-Za-z0-9_-]*/.source,
		kind: (text) => (text === 'true' || text === 'false' ? 'bool' : 'plain'),
	},
	{ pattern: /[{}\[\],.]/.source, kind: 'punc' },
];

function findTopLevelEquals(line: string): number {
	let quote = '';
	for (let i = 0; i < line.length; i += 1) {
		const ch = line[i];
		if (quote) {
			if (ch === '\\' && quote === '"') i += 1;
			else if (ch === quote) quote = '';
		} else if (ch === '"' || ch === "'") {
			quote = ch;
		} else if (ch === '=') {
			return i;
		}
	}
	return -1;
}

function highlightTomlLine(line: string): string {
	const indentMatch = /^[ \t]*/.exec(line);
	const indent = indentMatch ? indentMatch[0] : '';
	const rest = line.slice(indent.length);
	let out = escapeHtml(indent);
	if (!rest) return out;
	if (/^#/.test(rest)) return out + span('com', rest);
	const headerMatch = /^(\[+)([^\]]+)(\]+)(.*)$/.exec(rest);
	if (headerMatch && !rest.includes('=')) {
		out += span('punc', headerMatch[1]);
		out += span('key', headerMatch[2]);
		out += span('punc', headerMatch[3]);
		out += tokenize(headerMatch[4], TOML_VALUE_RULES);
		return out;
	}
	const eq = findTopLevelEquals(rest);
	if (eq !== -1) {
		const rawKey = rest.slice(0, eq);
		const trailing = /[ \t]*$/.exec(rawKey);
		const ws = trailing ? trailing[0] : '';
		const key = rawKey.slice(0, rawKey.length - ws.length);
		out += span('key', key);
		out += escapeHtml(ws);
		out += span('op', '=');
		out += tokenize(rest.slice(eq + 1), TOML_VALUE_RULES);
		return out;
	}
	out += tokenize(rest, TOML_VALUE_RULES);
	return out;
}

function highlightToml(code: string): string {
	return code.split('\n').map(highlightTomlLine).join('\n');
}

/* ---------- Shell: bash / sh / pwsh / powershell ---------- */

const BASH_KEYWORDS = new Set([
	'if', 'then', 'else', 'elif', 'fi', 'for', 'in', 'do', 'done', 'while', 'case', 'esac',
	'function', 'local', 'export', 'return', 'set', 'unset', 'source', 'readonly', 'declare',
	'select', 'until', 'time', 'alias', 'unaliased', 'shift', 'trap', 'eval', 'exec',
]);

const PWSH_KEYWORDS = new Set([
	'param', 'function', 'filter', 'if', 'else', 'elseif', 'switch', 'foreach', 'for', 'while',
	'do', 'until', 'try', 'catch', 'finally', 'throw', 'return', 'break', 'continue', 'class',
	'enum', 'using', 'begin', 'process', 'end', 'in', 'hidden', 'static', 'trap', 'data',
]);

function classifyShellWord(isPwsh: boolean): WordClassifier {
	return (text, code, end) => {
		const lower = isPwsh ? text.toLowerCase() : text;
		const keywords = isPwsh ? PWSH_KEYWORDS : BASH_KEYWORDS;
		if (keywords.has(lower)) return 'kw';
		if (lower === 'true' || lower === 'false' || lower === 'null') return 'bool';
		if (nextNonSpace(code, end) === '(') return 'fn';
		return 'plain';
	};
}

function shellRules(isPwsh: boolean): Rule[] {
	const rules: Rule[] = [
		{ pattern: /#[^\n]*/.source, kind: 'com' },
		{ pattern: /"(?:\\.|[^"\\])*"|'[^']*'/.source, kind: 'str' },
		{
			pattern: /\$(?:\{[^}\n]+\}|[A-Za-z_][A-Za-z0-9_]*(?::[A-Za-z_][A-Za-z0-9_]*)?|[0-9@#?*!$-])/.source,
			kind: 'var',
		},
		{ pattern: /(?<![\w-])--?[A-Za-z][A-Za-z0-9-]*/.source, kind: 'attr' },
		{ pattern: /\b\d+(?:\.\d+)?\b/.source, kind: 'num' },
	];
	if (isPwsh) {
		rules.push({ pattern: /[A-Za-z]+-[A-Za-z][A-Za-z0-9-]*/.source, kind: 'fn' });
	}
	rules.push(
		{ pattern: /[A-Za-z_][A-Za-z0-9_-]*/.source, kind: classifyShellWord(isPwsh) },
		{ pattern: /[|&;<>]|={1,2}/.source, kind: 'op' },
		{ pattern: /[(){}\[\],]/.source, kind: 'punc' },
	);
	return rules;
}

function highlightShell(code: string, isPwsh: boolean): string {
	return tokenize(code, shellRules(isPwsh));
}

/* ---------- SQL ---------- */

const SQL_KEYWORDS = new Set([
	'select', 'from', 'where', 'insert', 'into', 'values', 'update', 'set', 'delete', 'create',
	'table', 'if', 'not', 'exists', 'primary', 'key', 'foreign', 'references', 'join', 'left',
	'right', 'inner', 'outer', 'full', 'cross', 'on', 'group', 'by', 'order', 'asc', 'desc',
	'limit', 'offset', 'and', 'or', 'as', 'distinct', 'union', 'all', 'drop', 'index', 'view',
	'begin', 'commit', 'rollback', 'transaction', 'unique', 'default', 'integer', 'int', 'text',
	'real', 'blob', 'boolean', 'with', 'returning', 'alter', 'add', 'column', 'constraint',
	'check', 'cascade', 'conflict', 'do', 'nothing', 'using', 'case', 'when', 'then', 'else',
	'end', 'like', 'between', 'is', 'having', 'pragma', 'attach', 'database', 'vacuum', 'explain',
]);

function classifySql(text: string, code: string, end: number): TokenKind {
	const lower = text.toLowerCase();
	if (lower === 'true' || lower === 'false' || lower === 'null') return 'bool';
	if (SQL_KEYWORDS.has(lower)) return 'kw';
	if (nextNonSpace(code, end) === '(') return 'fn';
	return 'plain';
}

const SQL_RULES: Rule[] = [
	{ pattern: /--[^\n]*|\/\*[\s\S]*?\*\//.source, kind: 'com' },
	{ pattern: /'(?:''|[^'])*'/.source, kind: 'str' },
	{ pattern: /"(?:""|[^"])*"|`[^`]*`/.source, kind: 'key' },
	{ pattern: /\b\d+(?:\.\d+)?\b/.source, kind: 'num' },
	{ pattern: /[A-Za-z_][A-Za-z0-9_]*/.source, kind: classifySql },
	{ pattern: /[=<>!+\-*\/%|]+/.source, kind: 'op' },
	{ pattern: /[(),.;]/.source, kind: 'punc' },
];

/* ---------- Public API ---------- */

export function normalizeLanguage(lang: string): Language {
	const value = (lang || '').trim().toLowerCase();
	switch (value) {
		case 'odin':
			return 'odin';
		case 'yaml':
		case 'yml':
			return 'yaml';
		case 'toml':
			return 'toml';
		case 'json':
		case 'jsonc':
			return 'json';
		case 'sql':
		case 'sqlite':
			return 'sql';
		case 'bash':
		case 'sh':
		case 'shell':
		case 'zsh':
		case 'console':
			return 'bash';
		case 'pwsh':
		case 'powershell':
		case 'ps1':
			return 'pwsh';
		default:
			return 'text';
	}
}

export function highlightCode(code: string, lang = 'text'): string {
	switch (normalizeLanguage(lang)) {
		case 'odin':
			return tokenize(code, ODIN_RULES);
		case 'yaml':
			return highlightYaml(code);
		case 'toml':
			return highlightToml(code);
		case 'json':
			return tokenize(code, JSON_RULES);
		case 'sql':
			return tokenize(code, SQL_RULES);
		case 'bash':
			return highlightShell(code, false);
		case 'pwsh':
			return highlightShell(code, true);
		case 'text':
			return escapeHtml(code);
	}
}
