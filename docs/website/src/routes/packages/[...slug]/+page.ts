import { packages, pkgRel } from '$lib/docs';

export function entries() {
	return packages.map((pkg) => ({ slug: pkgRel(pkg) }));
}

export function load({ params }: { params: { slug: string } }) {
	return { slug: params.slug };
}
