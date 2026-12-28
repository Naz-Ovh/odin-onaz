import { error } from '@sveltejs/kit';
import {
	enrichPage,
	listPages,
	loadMenu,
	loadPageByPath,
	redirectFor,
	redirectKeys
} from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => {
	const seen = new Set<string>();
	const out: { slug: string }[] = [];
	for (const page of listPages('docs')) {
		if (!page.path.startsWith('/docs/')) continue;
		const slug = page.path.slice('/docs/'.length).replace(/^\/+|\/+$/g, '');
		if (!slug) continue;
		if (slug.startsWith('reference/')) continue;
		if (!seen.has(slug)) {
			seen.add(slug);
			out.push({ slug });
		}
	}
	for (const key of redirectKeys('/docs/')) {
		if (key.startsWith('/docs/reference/')) continue;
		const slug = key.slice('/docs/'.length);
		if (slug && !seen.has(slug)) {
			seen.add(slug);
			out.push({ slug });
		}
	}
	return out;
};

export const load: PageServerLoad = ({ params }) => {
	const fullPath = `/docs/${params.slug}`;
	const menu = loadMenu('docs');
	const redirectTo = redirectFor(fullPath);
	if (redirectTo) return { kind: 'redirect' as const, redirectTo, page: null, menu };
	const page = loadPageByPath('docs', fullPath);
	if (!page) error(404, 'Page not found.');
	enrichPage(page, 'docs');
	return { kind: 'page' as const, redirectTo: null, page, menu };
};
