import { listPages, loadMenu, packagesOfPart } from '#lib/server/data.ts';
import type { PageServerLoad } from './$types';

export const load: PageServerLoad = () => {
	const referencePages = listPages('docs')
		.filter((page) => page.path.startsWith('/docs/reference/'))
		.map((page) => ({ title: page.title, path: page.path, brief: page.brief }))
		.sort((a, b) => a.path.localeCompare(b.path));
	return {
		menu: loadMenu('docs'),
		part: 'docs' as const,
		packages: packagesOfPart('docs'),
		referencePages
	};
};
