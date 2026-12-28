// Types of the small JSON files in static/data, and route helpers shared by server and client code.

export interface SiteConfig {
	name: string;
	tagline: string;
	base_url: string;
	docs_base_path: string;
	repo_url: string;
	license: string;
}

export interface LibraryInfo {
	id: string;
	name: string;
	tagline: string;
	accent: string;
	home: string;
	docs: string;
}

export interface SiteData {
	site: SiteConfig;
	libraries: LibraryInfo[];
}

export interface MenuItem {
	title: string;
	path: string;
	items: MenuItem[];
}

// LinkCard is one entry of a card list; without href it is plain text, mono shows an import path.
export interface LinkCard {
	title: string;
	href?: string;
	brief?: string;
	mono?: boolean;
}

export interface MenuSection {
	title: string;
	items: MenuItem[];
}

export interface MenuPackage {
	import: string;
	path: string;
	title: string;
}

export interface LandingNumber {
	label: string;
	value: string;
	note: string;
}

export interface Landing {
	headline: string;
	text: string;
	code: string;
	numbers: LandingNumber[];
	drawing: string;
	does: string[];
	does_not: string[];
	codeHtml?: string;
	headlineHtml?: string;
	textHtml?: string;
	doesHtml?: string[];
	doesNotHtml?: string[];
}

export interface MenuData {
	id: string;
	name: string;
	tagline: string;
	accent: string;
	landing: Landing | null;
	menu: MenuSection[];
	packages: MenuPackage[];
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
	html?: string;
}

export interface ParagraphBlock {
	type: 'paragraph';
	text: string;
	html?: string;
}

export interface BulletsBlock {
	type: 'bullets';
	items: string[];
	itemsHtml?: string[];
}

export interface CodeBlockData {
	type: 'code';
	lang: string;
	title: string;
	code: string;
	svg?: string;
	svgHtml?: string;
	html?: string;
	titleHtml?: string;
}

export interface CalloutBlockData {
	type: 'callout';
	kind: CalloutKind;
	title: string;
	body: string;
	bodyHtml?: string;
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
	headersHtml?: string[];
	rowsHtml?: string[][];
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
	doHtml?: string;
	dontHtml?: string;
	noteHtml?: string;
	titleHtml?: string;
	titleId?: string;
}

export interface DoDontBlockData {
	type: 'do_dont';
	items: DoDontItem[];
}

export interface PackageRef {
	title: string;
	path: string;
	brief: string;
}

export interface PackageGroupBlockData {
	type: 'package_group';
	group_id: string;
	packages?: PackageRef[];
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

export interface PageRef {
	title: string;
	path: string;
}

export interface SeeLink {
	label: string;
	href: string;
}

export interface PageData {
	title: string;
	brief: string;
	briefHtml?: string;
	path: string;
	source: string;
	section: string;
	blocks: Block[];
	toc: TocEntry[];
	prev: PageRef | null;
	next: PageRef | null;
	see: PageRef[];
}

export interface SymbolTrap {
	wrong: string;
	right: string;
	why: string;
}

export interface SymbolField {
	name: string;
	type: string;
	comment: string;
	default: string;
}

export interface SymbolEnumValue {
	name: string;
	text: string;
	comment: string;
}

export interface SymbolEntry {
	name: string;
	kind: string;
	signature: string;
	file: string;
	line: number;
	platform: string;
	does: string;
	has_comment: boolean;
	fails: string;
	memory: string;
	thread: string;
	use: string;
	see: string;
	group: string;
	member_signatures?: string[];
	fields?: SymbolField[];
	enum_values?: SymbolEnumValue[];
	variants?: string[];
	alias_of?: string;
	alias_file?: string;
	alias_line?: number;
	target?: string;
	trap?: SymbolTrap;
	sigHtml?: string;
	sigHtmlFull?: string;
	seeLinks?: SeeLink[];
}

export interface SymbolGroup {
	id: string;
	title: string;
	symbols: SymbolEntry[];
}

export interface AiGuide {
	purpose: string;
	use_when: string;
	not_when: string;
	memory: string;
	errors: string;
	example_runs?: boolean;
	example: string;
	mistakes: string[];
}

export interface ReferenceData {
	title: string;
	brief: string;
	briefHtml?: string;
	import: string;
	path: string;
	highlights: string[];
	platforms: string[];
	groups: SymbolGroup[];
	ai: AiGuide | null;
}

export interface SearchShort {
	t: string;
	b: string;
	p: string;
	k: string;
	l?: string;
}

export interface PackageListItem {
	title: string;
	brief: string;
	path: string;
	import: string;
	library: string;
}

// importRel returns the import path without the onaz: prefix.
export function importRel(importPath: string): string {
	return importPath.replace(/^onaz:/, '');
}

// packageRoute returns the reference route of a package in one part.
export function packageRoute(part: string, importPath: string): string {
	const rel = importRel(importPath);
	if (part === 'docs') return `/docs/reference/${rel}`;
	return `/${part}/docs/reference/${rel}`;
}

// docsHome returns the docs index route of one part.
export function docsHome(part: string): string {
	return part === 'docs' ? '/docs' : `/${part}/docs`;
}

// referenceHome returns the reference index route of one part.
export function referenceHome(part: string): string {
	return part === 'docs' ? '/docs/reference' : `/${part}/docs/reference`;
}

// flattenMenu returns all menu items in display order.
export function flattenMenu(menu: MenuData): MenuItem[] {
	const out: MenuItem[] = [];
	const walk = (items: MenuItem[]): void => {
		for (const item of items) {
			out.push(item);
			walk(item.items ?? []);
		}
	};
	for (const section of menu.menu) walk(section.items);
	return out;
}

// firstGuidePath returns the first guide page path of a menu, or null.
export function firstGuidePath(menu: MenuData): string | null {
	for (const item of flattenMenu(menu)) {
		if (item.path.includes('/guides/')) return item.path;
	}
	const items = flattenMenu(menu);
	return items.length ? items[0].path : null;
}

// containsPath reports whether a menu item or its children use path.
export function containsPath(item: MenuItem, path: string): boolean {
	if (item.path === path) return true;
	return (item.items ?? []).some((child) => containsPath(child, path));
}
