// Server-only loading of the small JSON files in static/data, plus prerender enrichment.
// Highlighting and inline HTML run here, while prerendering, never in the browser.
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import type {
	Block,
	Landing,
	MenuData,
	PackageListItem,
	PackageRef,
	PageData,
	ReferenceData,
	SearchShort,
	SeeLink,
	SiteData,
	SymbolGroup,
	TocEntry
} from '#lib/data.ts';
import { importRel, packageRoute } from '#lib/data.ts';
import { highlightCode } from '#lib/highlight.ts';
import { renderInline } from '#lib/inline.ts';

// drawings holds every SVG file of src/lib/diagrams as text, by file path.
const drawings = import.meta.glob<string>('../diagrams/*.svg', { query: '?raw', import: 'default', eager: true });

// drawing returns one SVG by name. A page that names a missing file stops the build.
function drawing(name: string): string {
	const svg = drawings[`../diagrams/${name}.svg`];
	if (!svg) throw new Error(`no drawing src/lib/diagrams/${name}.svg`);
	return svg;
}

function resolveDataDir(): string {
	// Bundled server chunks live under .svelte-kit/, so import.meta.url does not
	// point at the source tree. The build and dev commands run in docs/website.
	const candidates = [
		join(process.cwd(), 'static/data'),
		join(process.cwd(), 'docs/website/static/data'),
		fileURLToPath(new URL('../../../static/data', import.meta.url))
	];
	for (const candidate of candidates) {
		if (existsSync(join(candidate, 'site.json'))) return candidate;
	}
	return candidates[0];
}

const DATA_DIR = resolveDataDir();

const siteCache = new Map<string, SiteData>();
const menuCache = new Map<string, MenuData>();
const redirectCache = new Map<string, Record<string, string>>();
const pageIndexCache = new Map<string, Map<string, PageData>>();
const pageFileCache = new Map<string, PageData>();
const referenceCache = new Map<string, ReferenceData>();
const referenceRawCache = new Map<string, ReferenceData | null>();
const symbolTitleCache = new Map<string, Set<string>>();
const seeIndexCache = new Map<string, { qualified: Map<string, string>; plain: Map<string, string> }>();

function readJson<T>(rel: string): T {
	const text = readFileSync(join(DATA_DIR, rel), 'utf8');
	return JSON.parse(text) as T;
}

function fileExists(rel: string): boolean {
	return existsSync(join(DATA_DIR, rel));
}

// loadSite reads data/site.json.
export function loadSite(): SiteData {
	const key = 'site';
	const hit = siteCache.get(key);
	if (hit) return hit;
	const data = readJson<SiteData>('site.json');
	siteCache.set(key, data);
	return data;
}

// libraryIds returns the key library ids in site order.
export function libraryIds(): string[] {
	return loadSite().libraries.map((lib) => lib.id);
}

// isLibrary reports whether id is a key library.
export function isLibrary(id: string): boolean {
	return libraryIds().includes(id);
}

// allParts returns the library ids plus the general part.
export function allParts(): string[] {
	return [...libraryIds(), 'docs'];
}

// partForPathname returns the library id, "docs", or "" for a URL path.
export function partForPathname(pathname: string): string {
	const first = pathname.split('/').filter(Boolean)[0] ?? '';
	if (isLibrary(first)) return first;
	if (first === 'docs') return 'docs';
	return '';
}

// loadMenu reads data/<part>/menu.json.
export function loadMenu(part: string): MenuData {
	const hit = menuCache.get(part);
	if (hit) return hit;
	const data = readJson<MenuData>(`${part}/menu.json`);
	menuCache.set(part, data);
	return data;
}

// loadRedirects reads data/redirects.json as a from-to map.
export function loadRedirects(): Record<string, string> {
	const hit = redirectCache.get('all');
	if (hit) return hit;
	const data = readJson<Record<string, string>>('redirects.json');
	redirectCache.set('all', data);
	return data;
}

// redirectFor returns the redirect target of a full path, or null.
export function redirectFor(fullPath: string): string | null {
	return loadRedirects()[fullPath] ?? null;
}

// redirectKeys returns redirect source paths starting with prefix.
export function redirectKeys(prefix: string): string[] {
	return Object.keys(loadRedirects()).filter((key) => key.startsWith(prefix));
}

function walkJson(dir: string, relBase: string, out: string[]): void {
	const abs = join(DATA_DIR, relBase, dir);
	if (!existsSync(abs)) return;
	for (const entry of readdirSync(abs, { withFileTypes: true })) {
		const rel = dir ? `${dir}/${entry.name}` : entry.name;
		if (entry.isDirectory()) walkJson(rel, relBase, out);
		else if (entry.isFile() && entry.name.endsWith('.json')) out.push(rel);
	}
}

// pageIndex maps each page path of one part to its page file content.
export function pageIndex(part: string): Map<string, PageData> {
	const hit = pageIndexCache.get(part);
	if (hit) return hit;
	const files: string[] = [];
	walkJson('', `${part}/pages`, files);
	const map = new Map<string, PageData>();
	for (const file of files) {
		const page = readJson<PageData>(`${part}/pages/${file}`);
		if (page.path) map.set(page.path, page);
	}
	pageIndexCache.set(part, map);
	return map;
}

// listPages returns all pages of one part.
export function listPages(part: string): PageData[] {
	return [...pageIndex(part).values()];
}

// loadPageByPath returns the page with a full path in one part, or null.
export function loadPageByPath(part: string, fullPath: string): PageData | null {
	return pageIndex(part).get(fullPath) ?? null;
}

// loadPageDirect reads data/<part>/pages/<rel>.json for a library page.
export function loadPageDirect(part: string, rel: string): PageData | null {
	const clean = rel.replace(/^\/+|\/+$/g, '');
	if (!clean || clean.includes('..')) return null;
	const key = `${part}/${clean}`;
	const hit = pageFileCache.get(key);
	if (hit) return hit;
	const file = `${part}/pages/${clean}.json`;
	if (!fileExists(file)) return null;
	const page = readJson<PageData>(file);
	pageFileCache.set(key, page);
	return page;
}

// loadReferenceRaw reads a reference file without enrichment, or null.
export function loadReferenceRaw(part: string, pkg: string): ReferenceData | null {
	const dashed = pkg.replace(/\//g, '-');
	const key = `${part}/${dashed}`;
	if (referenceRawCache.has(key)) return referenceRawCache.get(key) ?? null;
	const file = `${part}/reference/${dashed}.json`;
	const data = fileExists(file) ? readJson<ReferenceData>(file) : null;
	referenceRawCache.set(key, data);
	return data;
}

// loadReference reads and enriches a reference file, or null.
export function loadReference(part: string, pkg: string): ReferenceData | null {
	const dashed = pkg.replace(/\//g, '-');
	const key = `${part}/${dashed}`;
	const hit = referenceCache.get(key);
	if (hit) return hit;
	const ref = loadReferenceRaw(part, pkg);
	if (!ref) return null;
	enrichReference(ref, part);
	referenceCache.set(key, ref);
	return ref;
}

// symbolTitles returns the symbol titles ("package.name") of one library from its search file.
// It is empty for the general part, so general pages get no symbol marks.
export function symbolTitles(part: string): Set<string> {
	const hit = symbolTitleCache.get(part);
	if (hit) return hit;
	const titles = new Set<string>();
	if (isLibrary(part) && fileExists(`${part}/search.json`)) {
		for (const entry of readJson<SearchShort[]>(`${part}/search.json`)) {
			if (entry.k === 'symbol') titles.add(entry.t);
		}
	}
	symbolTitleCache.set(part, titles);
	return titles;
}

// kindBucket returns the kind group title for one symbol kind.
function kindBucket(kind: string): string {
	if (kind === 'procedure' || kind === 'procedure group') return 'Procedures';
	if (kind === 'constant' || kind === 'variable') return 'Constants';
	return 'Types';
}

// regroupByKind splits one huge group into Procedures, Types, and Constants.
// It applies when a package has no reference file and all names sit in one group.
function regroupByKind(ref: ReferenceData): void {
	if (ref.groups.length !== 1 || ref.groups[0].symbols.length <= 40) return;
	const order = ['Procedures', 'Types', 'Constants'];
	const buckets = new Map<string, SymbolGroup>();
	for (const sym of ref.groups[0].symbols) {
		const title = kindBucket(sym.kind);
		let group = buckets.get(title);
		if (!group) {
			group = { id: title.toLowerCase(), title, symbols: [] };
			buckets.set(title, group);
		}
		group.symbols.push(sym);
	}
	ref.groups = order.flatMap((title) => {
		const group = buckets.get(title);
		return group && group.symbols.length ? [group] : [];
	});
}

// seeIndex maps qualified ("package.name") and plain symbol names of one part to reference anchors.
function seeIndex(part: string): { qualified: Map<string, string>; plain: Map<string, string> } {
	const hit = seeIndexCache.get(part);
	if (hit) return hit;
	const qualified = new Map<string, string>();
	const plain = new Map<string, string>();
	if (fileExists(`${part}/menu.json`)) {
		for (const pkg of loadMenu(part).packages) {
			const raw = loadReferenceRaw(part, importRel(pkg.import));
			if (!raw) continue;
			const route = packageRoute(part, pkg.import);
			for (const group of raw.groups) {
				for (const sym of group.symbols) {
					const href = `${route}#${sym.name}`;
					const key = `${pkg.title}.${sym.name}`;
					if (!qualified.has(key)) qualified.set(key, href);
					if (!plain.has(sym.name)) plain.set(sym.name, href);
				}
			}
		}
	}
	const index = { qualified, plain };
	seeIndexCache.set(part, index);
	return index;
}

// resolveSeeLinks links the names of one See line to their reference entries, when they exist.
function resolveSeeLinks(ref: ReferenceData, part: string): void {
	const index = seeIndex(part);
	const own = new Set<string>();
	for (const group of ref.groups) for (const sym of group.symbols) own.add(sym.name);
	for (const group of ref.groups) {
		for (const sym of group.symbols) {
			if (!sym.see) continue;
			const links: SeeLink[] = [];
			for (const rawToken of sym.see.split(',')) {
				const token = rawToken.trim().replace(/\.$/, '');
				if (!token) continue;
				let href: string | undefined;
				if (token.includes('.')) href = index.qualified.get(token);
				else if (own.has(token)) href = `#${token}`;
				else href = index.plain.get(token);
				if (href) links.push({ label: token, href });
			}
			if (links.length) sym.seeLinks = links;
		}
	}
}

// enrichReference adds highlighted signatures, truncated after 14 lines, plus brief and See links.
export function enrichReference(ref: ReferenceData, part: string): void {
	regroupByKind(ref);
	ref.briefHtml = renderInline(ref.brief, { part, symbols: symbolTitles(part) });
	resolveSeeLinks(ref, part);
	for (const group of ref.groups) {
		for (const sym of group.symbols) {
			if (sym.sigHtml) continue;
			const lines = sym.signature.split('\n');
			if (lines.length > 14) {
				sym.sigHtml = highlightCode(lines.slice(0, 14).join('\n'), 'odin');
				sym.sigHtmlFull = highlightCode(sym.signature, 'odin');
			} else {
				sym.sigHtml = highlightCode(sym.signature, 'odin');
			}
		}
	}
}

// enrichLanding adds highlighted landing code and inline HTML for its texts.
export function enrichLanding(landing: Landing | null, part: string): Landing | null {
	if (!landing) return landing;
	const opts = { part, symbols: symbolTitles(part) };
	if (!landing.codeHtml && landing.code) {
		landing.codeHtml = highlightCode(landing.code, 'odin');
	}
	landing.headlineHtml = renderInline(landing.headline, opts);
	landing.textHtml = renderInline(landing.text, opts);
	landing.doesHtml = landing.does.map((item) => renderInline(item, opts));
	landing.doesNotHtml = landing.does_not.map((item) => renderInline(item, opts));
	return landing;
}

// slugifyText joins alphanumeric runs of text with hyphens, like the exporter heading anchors.
function slugifyText(text: string): string {
	let out = '';
	let pending = false;
	let has = false;
	for (const raw of text) {
		const c = raw >= 'A' && raw <= 'Z' ? raw.toLowerCase() : raw;
		if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
			if (pending && has) out += '-';
			out += c;
			pending = false;
			has = true;
		} else {
			pending = true;
		}
	}
	return has ? out : 'section';
}

// uniqueId returns base, or base-2, base-3, ... until the id is free in seen.
function uniqueId(base: string, seen: Set<string>): string {
	if (!seen.has(base)) {
		seen.add(base);
		return base;
	}
	for (let n = 2; ; n += 1) {
		const candidate = `${base}-${n}`;
		if (!seen.has(candidate)) {
			seen.add(candidate);
			return candidate;
		}
	}
}

// enrichPage adds highlighted code and inline HTML to every block, and rebuilds the toc in page order.
export function enrichPage(page: PageData, part: string): PageData {
	const opts = { part, symbols: symbolTitles(part) };
	page.briefHtml = renderInline(page.brief, opts);
	const toc: TocEntry[] = [];
	const seen = new Set<string>();
	for (const block of page.blocks) enrichBlock(block, opts, toc, seen);
	page.toc = toc;
	return page;
}

function enrichBlock(
	block: Block,
	opts: { part: string; symbols: Set<string> },
	toc: TocEntry[],
	seen: Set<string>
): void {
	switch (block.type) {
		case 'heading':
			block.html = renderInline(block.text, opts);
			toc.push({ level: block.level, id: block.id, text: block.text });
			seen.add(block.id);
			break;
		case 'paragraph':
			block.html = renderInline(block.text, opts);
			break;
		case 'bullets':
			block.itemsHtml = block.items.map((item) => renderInline(item, opts));
			break;
		case 'code':
			block.html = highlightCode(block.code, block.lang);
			block.titleHtml = renderInline(block.title, opts);
			if (block.svg) block.svgHtml = drawing(block.svg);
			break;
		case 'callout':
			block.bodyHtml = renderInline(block.body, opts);
			break;
		case 'tabs':
			for (const item of block.items) for (const child of item.blocks) enrichBlock(child, opts, toc, seen);
			break;
		case 'steps':
			for (const item of block.items) for (const child of item.blocks) enrichBlock(child, opts, toc, seen);
			break;
		case 'accordions':
			for (const item of block.items) for (const child of item.blocks) enrichBlock(child, opts, toc, seen);
			break;
		case 'table':
			block.headersHtml = block.headers.map((h) => renderInline(h, opts));
			block.rowsHtml = block.rows.map((row) => row.map((cell) => renderInline(cell, opts)));
			break;
		case 'do_dont':
			for (const item of block.items) {
				item.doHtml = highlightCode(item.do_code, item.lang);
				item.dontHtml = highlightCode(item.dont_code, item.lang);
				item.noteHtml = renderInline(item.note, opts);
				item.titleHtml = renderInline(item.title, opts);
				item.titleId = uniqueId(slugifyText(item.title), seen);
				if (item.title) toc.push({ level: 3, id: item.titleId, text: item.title });
			}
			break;
		case 'package_group':
			block.packages = resolvePackageGroup(block.group_id);
			break;
		case 'file_tree':
		case 'cards':
			break;
	}
}

// groupPrefixes maps an old package group id to import path prefixes.
const GROUP_PREFIXES: Record<string, string[]> = {
	net: ['net/'],
	db: ['db/', 'db'],
	crypto: ['crypto/'],
	encoding_compress: ['encoding/', 'compress/'],
	cli_text: ['clio', 'term/', 'term', 'text/'],
	app_gfx_platform: ['ui/app', 'gfx/', 'platform/', 'nimage/'],
	web_validation: ['ono/', 'ono', 'valo', 'ratelimit', 'net/http'],
	sdks: ['sdk/']
};

// resolvePackageGroup returns the packages of one old group id as plain refs.
export function resolvePackageGroup(groupId: string): PackageRef[] {
	const prefixes = GROUP_PREFIXES[groupId] ?? [groupId];
	const refs: PackageRef[] = [];
	for (const item of allPackages()) {
		const rel = item.import.replace(/^onaz:/, '');
		const hit = prefixes.some((prefix) =>
			prefix.endsWith('/') ? rel.startsWith(prefix) : rel === prefix || rel.startsWith(prefix + '/')
		);
		if (hit) refs.push({ title: item.import, path: item.path, brief: item.brief });
	}
	return refs;
}

// allPackages lists every package of every part once, with its brief.
export function allPackages(): PackageListItem[] {
	const seen = new Set<string>();
	const out: PackageListItem[] = [];
	for (const part of allParts()) {
		const menu = loadMenu(part);
		for (const pkg of menu.packages) {
			if (seen.has(pkg.import)) continue;
			seen.add(pkg.import);
			const rel = pkg.import.replace(/^onaz:/, '');
			const ref = loadReferenceRaw(part, rel);
			out.push({
				title: pkg.title,
				brief: ref?.brief ?? '',
				path: packageRoute(part, pkg.import),
				import: pkg.import,
				library: part
			});
		}
	}
	out.sort((a, b) => a.import.localeCompare(b.import));
	return out;
}

// packagesOfPart lists the packages of one part.
export function packagesOfPart(part: string): PackageListItem[] {
	return allPackages().filter((pkg) => pkg.library === part);
}
