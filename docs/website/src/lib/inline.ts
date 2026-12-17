const SAFE_HREF = /^(?:\/(?!\/)|#|https?:\/\/)/i;
const INLINE_TOKEN = /(`[^`\n]+`)|(\*\*[^*\n]+\*\*)|(\*[^*\n]+\*)|(\[[^\]\n]+\]\([^)\s]+\))/;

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

export function isSafeHref(href: string): boolean {
	return SAFE_HREF.test(href.trim());
}

export function renderInline(input: string): string {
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
			output += `<code>${escapeHtml(token.slice(1, -1))}</code>`;
		} else if (match[2]) {
			output += `<strong>${renderInline(token.slice(2, -2))}</strong>`;
		} else if (match[3]) {
			output += `<em>${renderInline(token.slice(1, -1))}</em>`;
		} else if (match[4]) {
			const close = token.lastIndexOf(']');
			const label = token.slice(1, close);
			const rawHref = token.slice(close + 2, -1);
			if (isSafeHref(rawHref)) {
				const href = rawHref.trim();
				const external = /^https?:\/\//i.test(href);
				output += `<a href="${escapeAttr(href)}"${external ? ' target="_blank" rel="noopener noreferrer"' : ''}>${renderInline(label)}</a>`;
			} else {
				output += renderInline(label);
			}
		}
		index += match.index + token.length;
	}
	return output;
}
