import { allPackages } from '#lib/server/data.ts';
import type { PageServerLoad } from './$types';

export const load: PageServerLoad = () => {
	return { packages: allPackages() };
};
