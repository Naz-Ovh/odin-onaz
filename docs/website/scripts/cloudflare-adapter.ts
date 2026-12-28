// Cloudflare adapter that never lets a browser keep a missing file.
import { readFileSync, writeFileSync } from 'node:fs';
import adapter from '@sveltejs/adapter-cloudflare';
import type { Adapter } from '@sveltejs/kit';

const HEADERS = '.cloudflare/output/v1/workers/default/assets/_headers';
const FOREVER = 'Cache-Control: public, immutable, max-age=31536000';
const RECHECK = 'Cache-Control: public, max-age=0, must-revalidate';

// Cloudflare adds the headers to 404 answers too. For about a minute after a deploy a new
// file can be missing, and a 404 kept for a year breaks the page in that browser.
export function docsAdapter(): Adapter {
	const base = adapter({ worker: false });
	return {
		...base,
		async adapt(builder) {
			await base.adapt(builder);
			const headers = readFileSync(HEADERS, 'utf8');
			if (!headers.includes(FOREVER)) throw new Error(`${HEADERS}: the adapter changed its cache rule`);
			writeFileSync(HEADERS, headers.replaceAll(FOREVER, RECHECK));
		}
	};
}
