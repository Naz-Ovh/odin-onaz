import { error } from '@sveltejs/kit';
import { redirectFor, redirectKeys } from '#lib/server/data.ts';
import type { EntryGenerator, PageServerLoad } from './$types';

export const entries: EntryGenerator = () => {
	return redirectKeys('/packages/').map((key) => ({ slug: key.slice('/packages/'.length) }));
};

export const load: PageServerLoad = ({ params }) => {
	const redirectTo = redirectFor(`/packages/${params.slug}`);
	if (!redirectTo) error(404, 'Package page not found.');
	return { redirectTo };
};
