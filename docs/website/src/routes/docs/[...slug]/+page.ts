import { pages } from '$lib/docs';

export function entries() {
	return pages.map((page) => ({ slug: page.doc_path.replace(/^\/docs\/?/, '') }));
}

export function load({ params }: { params: { slug: string } }) {
	return { slug: params.slug };
}
