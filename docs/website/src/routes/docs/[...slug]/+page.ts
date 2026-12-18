import { allPages } from '$lib/docs';

export function entries() {
	return allPages.map((page) => ({ slug: page.doc_path.replace(/^\/docs\/?/, '') }));
}

export function load({ params }: { params: { slug: string } }) {
	return { slug: params.slug };
}
