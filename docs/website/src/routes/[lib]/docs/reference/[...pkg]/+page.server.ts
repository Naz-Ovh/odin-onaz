import { error } from '@sveltejs/kit';
import { importRel } from '#lib/data.ts';
import {
	isLibrary,
	libraryIds,
	loadMenu,
	loadReference,
	redirectFor
} from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => {
	const out: { lib: string; pkg: string }[] = [];
	for (const lib of libraryIds()) {
		for (const pkg of loadMenu(lib).packages) {
			out.push({ lib, pkg: importRel(pkg.import) });
		}
	}
	return out;
};

export const load: PageServerLoad = ({ params }) => {
	if (!isLibrary(params.lib)) error(404, 'Unknown library.');
	const fullPath = `/${params.lib}/docs/reference/${params.pkg}`;
	const redirectTo = redirectFor(fullPath);
	const menu = loadMenu(params.lib);
	if (redirectTo) return { kind: 'redirect' as const, redirectTo, reference: null, menu, lib: params.lib };
	const reference = loadReference(params.lib, params.pkg);
	if (!reference) error(404, 'Reference page not found.');
	return { kind: 'reference' as const, redirectTo: null, reference, menu, lib: params.lib };
};
