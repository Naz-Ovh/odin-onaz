import { error } from '@sveltejs/kit';
import { importRel, packageRoute, type LinkCard } from '#lib/data.ts';
import { isLibrary, libraryIds, loadMenu, loadReferenceRaw } from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => libraryIds().map((lib) => ({ lib }));

export const load: PageServerLoad = ({ params }) => {
	if (!isLibrary(params.lib)) error(404, 'Unknown library.');
	const menu = loadMenu(params.lib);
	const cards: LinkCard[] = menu.packages.map((pkg) => ({
		title: pkg.import,
		href: packageRoute(params.lib, pkg.import),
		brief: loadReferenceRaw(params.lib, importRel(pkg.import))?.brief || pkg.title,
		mono: true
	}));
	return { menu, cards, lib: params.lib, part: params.lib };
};
