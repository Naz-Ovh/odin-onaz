// Checks the finished site in .cloudflare/output/: title, one h1, internal links, anchors, redirect targets, and exported data.
// Run with: bun run scripts/check-site.ts
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative } from 'node:path';

const buildDir = new URL('../.cloudflare/output/v1/workers/default/assets', import.meta.url).pathname.replace(/\/$/, '');
const siteOrigin = 'https://onaz.naz.ovh';

const errors: string[] = [];

function walk(dir: string, out: string[]): void {
	for (const entry of readdirSync(dir, { withFileTypes: true })) {
		const full = join(dir, entry.name);
		if (entry.isDirectory()) walk(full, out);
		else if (entry.isFile()) out.push(full);
	}
}

function decodeEntities(text: string): string {
	return text
		.replace(/&quot;/g, '"')
		.replace(/&#39;/g, "'")
		.replace(/&lt;/g, '<')
		.replace(/&gt;/g, '>')
		.replace(/&amp;/g, '&');
}

function routeOf(file: string): string {
	// trailingSlash is "never", so route /a/b is a/b.html and /a/index is a/index.html.
	const rel = relative(buildDir, file).split('\\').join('/');
	if (rel === 'index.html') return '/';
	return '/' + rel.replace(/\.html$/, '');
}

function normalizePath(path: string): string {
	const clean = path.split(/[?#]/)[0];
	if (clean.length > 1 && clean.endsWith('/')) return clean.slice(0, -1);
	return clean || '/';
}

function isFileRoute(path: string): boolean {
	const full = join(buildDir, path);
	try {
		return existsSync(full) && statSync(full).isFile();
	} catch {
		return false;
	}
}

const files: string[] = [];
walk(buildDir, files);
const htmlFiles = files.filter((file) => file.endsWith('.html')).sort();

const routeToFile = new Map<string, string>();
const idsByRoute = new Map<string, Set<string>>();
const textByFile = new Map<string, string>();

for (const file of htmlFiles) {
	const text = readFileSync(file, 'utf8');
	textByFile.set(file, text);
	const route = routeOf(file);
	routeToFile.set(normalizePath(route), file);
	const ids = new Set<string>();
	for (const match of text.matchAll(/\sid="([^"]*)"/g)) {
		ids.add(decodeEntities(match[1]));
	}
	idsByRoute.set(normalizePath(route), ids);
}

function checkTarget(fromRoute: string, rawHref: string, kind: string): void {
	let href = rawHref.trim();
	if (!href || href.startsWith('mailto:') || href.startsWith('tel:') || href.startsWith('javascript:')) return;
	if (href.startsWith(siteOrigin)) href = href.slice(siteOrigin.length) || '/';
	if (href.startsWith('//')) return;
	if (/^[a-z][a-z0-9+.-]*:/i.test(href) && !href.startsWith('/')) return;

	let pathname: string;
	let hash = '';
	if (href.startsWith('#')) {
		pathname = fromRoute;
		hash = href.slice(1);
	} else if (href.startsWith('/')) {
		const hashAt = href.indexOf('#');
		pathname = hashAt >= 0 ? href.slice(0, hashAt) : href;
		hash = hashAt >= 0 ? href.slice(hashAt + 1) : '';
	} else {
		// Relative link: resolve against the directory of the current route.
		const base = fromRoute.endsWith('/') ? fromRoute : fromRoute.slice(0, fromRoute.lastIndexOf('/') + 1);
		const joined = new URL(base + href.split('#')[0], 'https://local').pathname;
		const hashAt = href.indexOf('#');
		pathname = joined;
		hash = hashAt >= 0 ? href.slice(hashAt + 1) : '';
	}
	pathname = normalizePath(decodeURIComponent(pathname));
	const targetFile = routeToFile.get(pathname);

	if (!targetFile) {
		if (isFileRoute(pathname)) return;
		errors.push(`${fromRoute}: dead ${kind} link "${rawHref}" (resolved ${pathname})`);
		return;
	}
	if (hash) {
		const anchor = decodeURIComponent(hash);
		const ids = idsByRoute.get(pathname);
		if (!ids || !ids.has(anchor)) {
			errors.push(`${fromRoute}: dead anchor "${rawHref}" (no id ${anchor} on ${pathname})`);
		}
	}
}

let pageCount = 0;
for (const file of htmlFiles) {
	pageCount++;
	const text = textByFile.get(file) ?? '';
	const route = routeOf(file);

	const titleMatch = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(text);
	if (!titleMatch || !titleMatch[1].trim()) errors.push(`${route}: page without <title>`);

	const h1Count = (text.match(/<h1[\s>]/gi) ?? []).length;
	if (h1Count === 0) errors.push(`${route}: page without <h1>`);
	if (h1Count > 1) errors.push(`${route}: page with ${h1Count} <h1> elements`);

	for (const match of text.matchAll(/href="([^"]*)"/g)) {
		checkTarget(route, decodeEntities(match[1]), 'internal');
	}

	if (/http-equiv="refresh"/i.test(text)) {
		const refresh = /http-equiv="refresh"[^>]*content="[^"]*url=([^";]+)"/i.exec(text);
		if (!refresh || !refresh[1].trim()) {
			errors.push(`${route}: redirect without a target`);
		} else {
			checkTarget(route, decodeEntities(refresh[1].trim()), 'redirect');
		}
	}
}

// Every search hit must have its page, and every symbol hit its anchor on that page.
interface SearchHit {
	t: string;
	b: string;
	p: string;
	k: string;
	l?: string;
}

const searchFiles = files.filter((file) => {
	const rel = relative(buildDir, file).split('\\').join('/');
	return rel === 'data/search.json' || /^data\/[^/]+\/search\.json$/.test(rel);
});

const symbolTitlesByLib = new Map<string, Set<string>>();
for (const file of searchFiles) {
	const rel = relative(buildDir, file).split('\\').join('/');
	const libMatch = /^data\/([^/]+)\/search\.json$/.exec(rel);
	let hits: SearchHit[] = [];
	try {
		hits = JSON.parse(readFileSync(file, 'utf8')) as SearchHit[];
	} catch {
		errors.push(`${rel}: search data does not parse`);
		continue;
	}
	if (libMatch) {
		const titles = symbolTitlesByLib.get(libMatch[1]) ?? new Set<string>();
		for (const hit of hits) if (hit.k === 'symbol') titles.add(hit.t);
		symbolTitlesByLib.set(libMatch[1], titles);
	}
	for (const hit of hits) {
		const pathname = normalizePath(decodeURIComponent(hit.p.split('#')[0]));
		if (!routeToFile.has(pathname) && !isFileRoute(pathname)) {
			errors.push(`search hit ${hit.t}: dead page ${hit.p}`);
			continue;
		}
		if (hit.k === 'symbol') {
			const anchor = hit.t.slice(hit.t.lastIndexOf('.') + 1);
			const ids = idsByRoute.get(pathname);
			if (!ids || !ids.has(anchor)) {
				errors.push(`search hit ${hit.t}: no anchor ${anchor} on ${pathname}`);
			}
		}
	}
}

// Every data-sym mark in a built page must exist in the search data of its library.
for (const file of htmlFiles) {
	const text = textByFile.get(file) ?? '';
	const route = routeOf(file);
	for (const match of text.matchAll(/data-sym-lib="([^"]*)" data-sym="([^"]*)"/g)) {
		const lib = decodeEntities(match[1]);
		const key = decodeEntities(match[2]);
		const titles = symbolTitlesByLib.get(lib);
		if (!titles || !titles.has(key)) {
			errors.push(`${route}: data-sym ${key} not found in ${lib} search data`);
		}
	}
}

// The export lists every file it wrote in data/files.json: all must be in the build, and all JSON must parse.
let dataCount = 0;
const listed = JSON.parse(readFileSync(join(buildDir, 'data/files.json'), 'utf8')) as string[];
if (!listed.length) errors.push('data/files.json lists no files');
for (const name of listed) {
	dataCount++;
	const full = join(buildDir, name);
	if (!existsSync(full) || statSync(full).size === 0) {
		errors.push(`${name}: exported file is missing or empty in the build`);
		continue;
	}
	if (!name.endsWith('.json')) continue;
	try {
		JSON.parse(readFileSync(full, 'utf8'));
	} catch {
		errors.push(`${name}: does not parse as JSON`);
	}
}

if (errors.length) {
	console.error(`check-site: ${errors.length} problem(s) in ${pageCount} pages`);
	for (const error of errors.slice(0, 100)) console.error(`  ${error}`);
	process.exit(1);
}

console.log(`check-site: ok, ${pageCount} pages, ${dataCount} exported files`);
