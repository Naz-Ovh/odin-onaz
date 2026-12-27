const SAFE_HREF = /^(?:\/(?!\/)|#|https?:\/\/)/i;
const INLINE_TOKEN = /(`[^`\n]+`)|(\*\*[^*\n]+\*\*)|(\*[^*\n]+\*)|(\[[^\]\n]+\]\([^)\s]+\))/;
const SYMBOL_CODE = /^([a-z][a-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)(?:\([\s\S]*\)|\{[\s\S]*\})?$/;

export interface InlineOptions {
	part?: string;
	symbols?: ReadonlySet<string>;
}

export function escapeHtml(value: string): string {
	return value
		.replace(/&/g, '&amp;')
		.replace(/</g, '&lt;')
		.replace(/>/g, '&gt;')
		.replace(/"/g, '&quot;');
}

function escapeAttr(value: string): string {
	return escapeHtml(value).replace(/'/g, '&#39;');
}

// inlinePlain returns the text of inline markup without backticks or link syntax, for titles and toc entries.
export function inlinePlain(input: string): string {
	return input
		.replace(/`([^`]*)`/g, '$1')
		.replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
		.replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
		.replace(/\*\*([^*]+)\*\*/g, '$1')
		.replace(/\*([^*]+)\*/g, '$1')
		.replace(/`/g, '');
}

export function isSafeHref(href: string): boolean {
	return SAFE_HREF.test(href.trim());
}

function codeHtml(inner: string, opts?: InlineOptions): string {
	const match = SYMBOL_CODE.exec(inner.trim());
	if (match && opts?.part && opts.symbols?.has(`${match[1]}.${match[2]}`)) {
		return `<code class="sym-code" tabindex="0" data-sym-lib="${escapeAttr(opts.part)}" data-sym="${escapeAttr(`${match[1]}.${match[2]}`)}">${escapeHtml(inner)}</code>`;
	}
	return `<code>${escapeHtml(inner)}</code>`;
}

export function renderInline(input: string, opts?: InlineOptions): string {
	if (!input) return '';
	let output = '';
	let index = 0;
	while (index < input.length) {
		const rest = input.slice(index);
		const match = INLINE_TOKEN.exec(rest);
		if (!match) {
			output += escapeHtml(rest);
			break;
		}
		output += escapeHtml(rest.slice(0, match.index));
		const token = match[0];
		if (match[1]) {
			output += codeHtml(token.slice(1, -1), opts);
		} else if (match[2]) {
			output += `<strong>${renderInline(token.slice(2, -2), opts)}</strong>`;
		} else if (match[3]) {
			output += `<em>${renderInline(token.slice(1, -1), opts)}</em>`;
		} else if (match[4]) {
			const close = token.lastIndexOf(']');
			const label = token.slice(1, close);
			const rawHref = token.slice(close + 2, -1);
			if (isSafeHref(rawHref)) {
				const href = rawHref.trim();
				const external = /^https?:\/\//i.test(href);
				output += `<a href="${escapeAttr(href)}"${external ? ' target="_blank" rel="noopener noreferrer"' : ''}>${renderInline(label, opts)}</a>`;
			} else {
				output += renderInline(label, opts);
			}
		}
		index += match.index + token.length;
	}
	return output;
}
