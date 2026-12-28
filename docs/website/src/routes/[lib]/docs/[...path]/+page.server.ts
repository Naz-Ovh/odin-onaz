import { error } from '@sveltejs/kit';
import { flattenMenu } from '#lib/data.ts';
import {
	enrichPage,
	isLibrary,
	libraryIds,
	loadMenu,
	loadPageDirect,
	redirectFor
} from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => {
	const out: { lib: string; path: string }[] = [];
	for (const lib of libraryIds()) {
		const menu = loadMenu(lib);
		const prefix = `/${lib}/docs/`;
		for (const item of flattenMenu(menu)) {
			if (!item.path.startsWith(prefix)) continue;
			const path = item.path.slice(prefix.length);
			if (path.startsWith('reference/') || path === 'reference') continue;
			if (path) out.push({ lib, path });
		}
	}
	return out;
};

export const load: PageServerLoad = ({ params }) => {
	if (!isLibrary(params.lib)) error(404, 'Unknown library.');
	const fullPath = `/${params.lib}/docs/${params.path}`;
	const redirectTo = redirectFor(fullPath);
	if (redirectTo) {
		return { kind: 'redirect' as const, redirectTo, page: null, menu: loadMenu(params.lib), lib: params.lib };
	}
	const page = loadPageDirect(params.lib, params.path);
	if (!page) error(404, 'Page not found.');
	enrichPage(page, params.lib);
	return { kind: 'page' as const, redirectTo: null, page, menu: loadMenu(params.lib), lib: params.lib };
};
