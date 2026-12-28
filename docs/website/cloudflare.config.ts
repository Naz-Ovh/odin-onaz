import { defineConfig } from 'cf/config';

// Cloudflare settings of https://onaz.naz.ovh.
export default defineConfig({
	// The account that owns naz.ovh. This is an identifier, not a secret.
	accountId: '1b42ba38ff62056bd4bda2fed0cb32af',
	worker: {
		name: 'onaz-docs',
		compatibilityDate: '2026-12-28',
		domains: ['onaz.naz.ovh'],
		workersDev: false,
		previewUrls: false,
		assets: {
			htmlHandling: 'drop-trailing-slash',
			notFoundHandling: '404-page',
		},
	},
});
