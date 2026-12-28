import { highlightCode } from '#lib/highlight.ts';
import { allPackages, loadSite } from '#lib/server/data.ts';
import type { PageServerLoad } from './$types';
import config from '../../samples/config/main.odin?raw';
import database from '../../samples/database/users.odin?raw';
import desktop from '../../samples/desktop/main.odin?raw';
import web from '../../samples/web/main.odin?raw';

// The samples are real programs in docs/website/samples, so `just check` compiles them.
const PREVIEWS = [
	{ label: 'Database', file: 'users.odin', code: database },
	{ label: 'Web server', file: 'main.odin', code: web },
	{ label: 'Desktop app', file: 'main.odin', code: desktop },
	{ label: 'Config file', file: 'main.odin', code: config }
];

// USES says in a few words what each key library is for.
const USES: Record<string, string> = {
	ono: 'Web servers',
	valo: 'Check input data',
	clio: 'Command line tools',
	ui: 'Desktop apps',
	chain: 'Blockchains',
	pack: 'App installers'
};

export const load: PageServerLoad = () => {
	const cards = loadSite().libraries.map((lib) => {
		const use = USES[lib.id];
		if (!use) throw new Error(`no home page text for library ${lib.id}`);
		return { id: lib.id, name: lib.name, home: lib.home, use };
	});
	const previews = PREVIEWS.map((preview) => {
		const code = preview.code.trimEnd();
		return { ...preview, code, html: highlightCode(code, 'odin') };
	});
	return { cards, previews, totalPackages: allPackages().length };
};
