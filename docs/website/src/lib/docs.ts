import raw from './generated/docs-data.json';

export interface Site {
	name: string;
	tagline: string;
	base_url: string;
	docs_base_path: string;
	repo_url: string;
	license: string;
}

export interface TocEntry {
	level: number;
	id: string;
	text: string;
}

export interface TreeNode {
	name: string;
	children: TreeNode[];
}

export type CalloutKind = 'info' | 'warn' | 'tip';

export interface HeadingBlock {
	type: 'heading';
	level: number;
	id: string;
	text: string;
}

export interface ParagraphBlock {
	type: 'paragraph';
	text: string;
}

export interface BulletsBlock {
	type: 'bullets';
	items: string[];
}

export interface CodeBlockData {
	type: 'code';
	lang: string;
	title: string;
	code: string;
}

export interface CalloutBlockData {
	type: 'callout';
	kind: CalloutKind;
	title: string;
	body: string;
}

export interface TabItem {
	label: string;
	blocks: Block[];
}

export interface TabsBlockData {
	type: 'tabs';
	items: TabItem[];
}

export interface StepItem {
	title: string;
	blocks: Block[];
}

export interface StepsBlockData {
	type: 'steps';
	items: StepItem[];
}

export interface TableBlockData {
	type: 'table';
	headers: string[];
	rows: string[][];
}

export interface FileTreeBlockData {
	type: 'file_tree';
	nodes: TreeNode[];
}

export interface CardItem {
	key: string;
	href: string;
	title: string;
	description: string;
}

export interface CardsBlockData {
	type: 'cards';
	items: CardItem[];
}

export interface AccordionItem {
	title: string;
	blocks: Block[];
}

export interface AccordionsBlockData {
	type: 'accordions';
	items: AccordionItem[];
}

export interface DoDontItem {
	title: string;
	lang: string;
	do_code: string;
	dont_code: string;
	note: string;
}

export interface DoDontBlockData {
	type: 'do_dont';
	items: DoDontItem[];
}

export interface PackageGroupBlockData {
	type: 'package_group';
	group_id: string;
}

export type Block =
	| HeadingBlock
	| ParagraphBlock
	| BulletsBlock
	| CodeBlockData
	| CalloutBlockData
	| TabsBlockData
	| StepsBlockData
	| TableBlockData
	| FileTreeBlockData
	| CardsBlockData
	| AccordionsBlockData
	| DoDontBlockData
	| PackageGroupBlockData;

export interface ApiItem {
	name: string;
	sig: string;
	brief: string;
	details: string;
	example: string;
}

export type PackageApi = ApiItem;

export interface PackageSpec {
	import_path: string;
	name: string;
	path: string;
	brief: string;
	details: string;
	status: string;
	guide: string;
	example: string;
	platforms: string[];
	wasm_safe: boolean;
	depends: string[];
	highlights: string[];
	api: ApiItem[];
}

export interface PackageGroup {
	id: string;
	title: string;
	description: string;
	packages: PackageSpec[];
}

export interface Page {
	key: string;
	slug: string;
	folder: string;
	parent: string;
	doc_path: string;
	url: string;
	title: string;
	brief: string;
	aliases: string[];
	see: string[];
	toc: TocEntry[];
	blocks: Block[];
	children: Page[];
}

export interface Section {
	id: string;
	folder: string;
	title: string;
	pages: Page[];
}

export interface SearchEntry {
	kind: 'page' | 'package';
	id: string;
	title: string;
	brief: string;
	path: string;
	section: string;
	keywords: string[];
}

export interface DocsData {
	site: Site;
	sections: Section[];
	package_groups: PackageGroup[];
	search: SearchEntry[];
}

const data = raw as unknown as DocsData;

export const site: Site = data.site;
export const sections: Section[] = data.sections;
export const packageGroups: PackageGroup[] = data.package_groups;
export const searchEntries: SearchEntry[] = data.search;
export const docsBasePath: string = data.site.docs_base_path.replace(/\/$/, '') || '/docs';
export const pages: Page[] = data.sections.flatMap((section) => section.pages);

function flattenPageTree(list: Page[], out: Page[]): Page[] {
	for (const page of list) {
		out.push(page);
		const children = page.children ?? [];
		if (children.length) flattenPageTree(children, out);
	}
	return out;
}

export const allPages: Page[] = data.sections.flatMap((section) => flattenPageTree(section.pages, []));
export const packages: PackageSpec[] = data.package_groups.flatMap((group) => group.packages);
export const totalPackages: number = packages.length;

export function pkgRel(pkg: PackageSpec): string {
	return pkg.import_path.replace(/^onaz:/, '');
}

export function pkgRelPath(value: string): string {
	let path = value.trim();
	if (path.startsWith('/packages/')) path = path.slice('/packages/'.length);
	if (path.startsWith('onaz:')) path = path.slice('onaz:'.length);
	else if (path.startsWith('lib/')) path = path.slice('lib/'.length);
	return path.replace(/^\/+|\/+$/g, '');
}

export function pkgUrl(value: PackageSpec | string): string {
	const rel = typeof value === 'string' ? pkgRelPath(value) : pkgRel(value);
	return `/packages/${rel}`;
}

const pageByKey = new Map<string, Page>();
const pageByAlias = new Map<string, Page>();
for (const page of allPages) {
	pageByKey.set(page.key, page);
	for (const alias of page.aliases ?? []) {
		if (!pageByAlias.has(alias)) pageByAlias.set(alias, page);
	}
}

const packageByRel = new Map<string, PackageSpec>();
const packageByImport = new Map<string, PackageSpec>();
const groupByRel = new Map<string, PackageGroup>();
for (const group of packageGroups) {
	for (const pkg of group.packages) {
		const rel = pkgRel(pkg);
		packageByRel.set(rel, pkg);
		packageByImport.set(pkg.import_path, pkg);
		groupByRel.set(rel, group);
	}
}

export function getPageByKey(key: string): Page | undefined {
	return pageByKey.get(key) ?? pageByAlias.get(key);
}

function trimRoute(value: string): string {
	return value.replace(/^\/+|\/+$/g, '').replace(/\/+/g, '/');
}

export function getPageBySlug(slug: string): Page | undefined {
	const clean = trimRoute(slug).replace(/^docs(?:\/|$)/, '');
	if (!clean || clean === 'index') return getPageByKey('overview');
	const normalized = clean.replace(/^index\//, '');
	for (const page of allPages) {
		const folder = trimRoute(page.folder ?? '');
		const slugPart = trimRoute(page.slug || page.key);
		const route = [folder, slugPart].filter(Boolean).join('/');
		const docRoute = trimRoute(page.doc_path.replace(/^\/docs\/?/, ''));
		if (route === clean || docRoute === clean) return page;
	}
	for (const page of allPages) {
		const slugPart = trimRoute(page.slug || page.key);
		if (
			slugPart === normalized ||
			page.key === normalized ||
			(page.aliases ?? []).includes(normalized)
		) {
			return page;
		}
	}
	return undefined;
}

export function getPageAncestors(page: Page): Page[] {
	const ancestors: Page[] = [];
	const seen = new Set<string>([page.key]);
	let parentKey = page.parent;
	while (parentKey && !seen.has(parentKey)) {
		seen.add(parentKey);
		const parent = getPageByKey(parentKey);
		if (!parent) break;
		ancestors.push(parent);
		parentKey = parent.parent;
	}
	return ancestors;
}

export function pageHasDescendant(page: Page, activeKey: string): boolean {
	if (activeKey && page.key === activeKey) return true;
	return (page.children ?? []).some((child) => pageHasDescendant(child, activeKey));
}

export function getPrevNextPages(input: Page | string): { prev: Page | null; next: Page | null } {
	const key =
		typeof input === 'string'
			? (getPageByKey(input)?.key ?? getPageBySlug(input)?.key)
			: input.key;
	const index = allPages.findIndex((page) => page.key === key);
	if (index === -1) return { prev: null, next: null };
	return {
		prev: index > 0 ? allPages[index - 1] : null,
		next: index < allPages.length - 1 ? allPages[index + 1] : null,
	};
}

export function pageHref(pageOrKey: Page | string): string {
	const page =
		typeof pageOrKey === 'string'
			? (getPageByKey(pageOrKey) ?? getPageBySlug(pageOrKey))
			: pageOrKey;
	if (!page) return docsBasePath;
	return page.key === 'overview' ? docsBasePath : page.doc_path;
}

export function normalizeHref(href: string): string {
	if (href === '/docs/index' || href === '/docs/index/' || href === '/docs/') return docsBasePath;
	if (href.startsWith('lib/') || href.startsWith('onaz:')) return pkgUrl(href);
	return href;
}

export function getPackageBySlug(slug: string): PackageSpec | undefined {
	const rel = pkgRelPath(slug);
	return packageByRel.get(rel) ?? packages.find((pkg) => pkg.path === slug || pkg.import_path === slug);
}

export function getPackageByImport(importPath: string): PackageSpec | undefined {
	const direct = packageByImport.get(importPath);
	if (direct) return direct;
	const rel = pkgRelPath(importPath);
	const byRel = packageByRel.get(rel);
	if (byRel) return byRel;
	const lower = importPath.toLowerCase();
	return packages.find(
		(pkg) => pkg.import_path.toLowerCase() === lower || pkg.path.toLowerCase() === lower || pkg.name.toLowerCase() === lower,
	);
}

export function getPackageGroup(pkg: PackageSpec): PackageGroup | undefined {
	return groupByRel.get(pkgRel(pkg));
}

export function getPackageGroupById(id: string): PackageGroup | undefined {
	return packageGroups.find((group) => group.id === id);
}

export function getGuidePage(guide: string): Page | undefined {
	if (!guide) return undefined;
	return getPageByKey(guide) ?? getPageBySlug(guide);
}

export function guideHref(guide: string): string | null {
	const page = getGuidePage(guide);
	return page ? pageHref(page) : null;
}

export function searchEntryHref(entry: SearchEntry): string {
	if (entry.kind === 'package') {
		const pkg = getPackageByImport(entry.id) ?? getPackageBySlug(entry.id) ?? packages.find((item) => item.path === entry.path);
		return pkg ? pkgUrl(pkg) : pkgUrl(entry.id || entry.path);
	}
	const page = getPageByKey(entry.id) ?? getPageBySlug(entry.id);
	return page ? pageHref(page) : normalizeHref(entry.path);
}

export function searchEntryPath(entry: SearchEntry): string {
	if (entry.kind === 'package') return entry.id;
	return normalizeHref(entry.path);
}
