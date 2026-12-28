import { error } from '@sveltejs/kit';
import { importRel } from '#lib/data.ts';
import {
	enrichPage,
	listPages,
	loadMenu,
	loadPageByPath,
	loadReference,
	packagesOfPart,
	redirectFor,
	redirectKeys
} from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => {
	const seen = new Set<string>();
	const out: { pkg: string }[] = [];
	const add = (pkg: string) => {
		if (pkg && !seen.has(pkg)) {
			seen.add(pkg);
			out.push({ pkg });
		}
	};
	for (const pkg of packagesOfPart('docs')) add(importRel(pkg.import));
	for (const page of listPages('docs')) {
		if (page.path.startsWith('/docs/reference/')) add(page.path.slice('/docs/reference/'.length));
	}
	for (const key of redirectKeys('/docs/reference/')) add(key.slice('/docs/reference/'.length));
	return out;
};

export const load: PageServerLoad = ({ params }) => {
	const fullPath = `/docs/reference/${params.pkg}`;
	const menu = loadMenu('docs');
	const redirectTo = redirectFor(fullPath);
	if (redirectTo) {
		return { kind: 'redirect' as const, redirectTo, reference: null, page: null, menu };
	}
	const reference = loadReference('docs', params.pkg);
	if (reference) {
		return { kind: 'reference' as const, redirectTo: null, reference, page: null, menu };
	}
	const page = loadPageByPath('docs', fullPath);
	if (!page) error(404, 'Reference page not found.');
	enrichPage(page, 'docs');
	return { kind: 'page' as const, redirectTo: null, reference: null, page, menu };
};
