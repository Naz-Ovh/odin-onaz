import { error } from '@sveltejs/kit';
import { isLibrary, libraryIds, loadMenu } from '$lib/server/data';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => libraryIds().map((lib) => ({ lib }));

export const load: PageServerLoad = ({ params }) => {
	if (!isLibrary(params.lib)) error(404, 'Unknown library.');
	return { menu: loadMenu(params.lib), lib: params.lib, part: params.lib };
};
