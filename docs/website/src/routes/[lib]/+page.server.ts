import { error } from '@sveltejs/kit';
import { enrichLanding, isLibrary, libraryIds, loadMenu } from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => {
	return libraryIds().map((lib) => ({ lib }));
};

export const load: PageServerLoad = ({ params }) => {
	if (!isLibrary(params.lib)) error(404, 'Unknown library.');
	const menu = loadMenu(params.lib);
	enrichLanding(menu.landing, params.lib);
	return { menu, lib: params.lib };
};
