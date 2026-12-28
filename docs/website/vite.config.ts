import { sveltekit } from '@sveltejs/kit/vite';
import { defineConfig } from 'vite';
import { docsAdapter } from './scripts/cloudflare-adapter.ts';

export default defineConfig({
	plugins: [
		sveltekit({
			// Every page is prerendered, so only files are deployed and no Worker code runs.
			// The settings are in cloudflare.config.ts; the build goes to .cloudflare/output/.
			adapter: docsAdapter(),
			// Not the default `_app`: some browsers keep 404 answers for those addresses until December 2027.
			appDir: '_onaz',
			// 404.html answers for unknown addresses at any depth, so its links must start at the root.
			paths: { relative: false },
		}),
	],
});
