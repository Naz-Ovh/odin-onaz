import { error } from '@sveltejs/kit';
import { enrichPage, loadMenu, loadPageByPath } from '#lib/server/data.ts';
import type { PageServerLoad } from './$types';

export const load: PageServerLoad = () => {
	const page = loadPageByPath('docs', '/docs/index');
	if (!page) error(404, 'Overview page not found.');
	enrichPage(page, 'docs');
	return { page, menu: loadMenu('docs'), part: 'docs' as const };
};
