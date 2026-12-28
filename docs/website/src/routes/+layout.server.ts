import {
	firstGuidePath,
	docsHome,
	referenceHome
} from '#lib/data.ts';
import {
	isLibrary,
	loadMenu,
	loadSite,
	partForPathname
} from '#lib/server/data.ts';
import type { LayoutServerLoad } from './$types';

export const load: LayoutServerLoad = ({ url }) => {
	const siteData = loadSite();
	const part = partForPathname(url.pathname);
	let currentName = siteData.site.name;
	let examplesHref = '/docs';
	if (isLibrary(part)) {
		const menu = loadMenu(part);
		currentName = menu.name;
		examplesHref = firstGuidePath(menu) ?? docsHome(part);
	} else if (part === 'docs') {
		const menu = loadMenu('docs');
		examplesHref = firstGuidePath(menu) ?? '/docs';
	}
	return {
		siteData,
		part,
		currentName,
		docsHref: docsHome(part || 'docs'),
		referenceHref: referenceHome(part || 'docs'),
		examplesHref
	};
};
