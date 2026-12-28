import { error } from '@sveltejs/kit';
import type { LinkCard, MenuItem } from '#lib/data.ts';
import { isLibrary, libraryIds, loadMenu, loadPageByPath } from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => libraryIds().map((lib) => ({ lib }));

// cardsOf lists menu entries and their children in menu order, each with the first line of its page.
function cardsOf(lib: string, items: MenuItem[]): LinkCard[] {
	return items.flatMap((item) => [
		{ title: item.title, href: item.path, brief: loadPageByPath(lib, item.path)?.brief },
		...cardsOf(lib, item.items ?? [])
	]);
}

export const load: PageServerLoad = ({ params }) => {
	if (!isLibrary(params.lib)) error(404, 'Unknown library.');
	const menu = loadMenu(params.lib);
	const sections = menu.menu.map((section) => ({
		title: section.title,
		cards: cardsOf(params.lib, section.items)
	}));
	return { menu, sections, lib: params.lib, part: params.lib };
};
