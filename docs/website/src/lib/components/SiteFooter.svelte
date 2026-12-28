<script lang="ts">
	import type { LibraryInfo, SiteConfig } from '#lib/data.ts';

	let { site, libraries }: { site: SiteConfig; libraries: LibraryInfo[] } = $props();
</script>

<footer class="site-footer">
	<div class="footer-grid">
		<div class="footer-brand">
			<a class="brand" href="/" aria-label="Onaz home">
				<svg class="brand-mark" viewBox="0 0 24 24" aria-hidden="true">
					<path d="M12 3.5 20.5 12 12 20.5 3.5 12Z" fill="none" stroke="currentColor" stroke-width="2" />
					<circle cx="12" cy="12" r="2" fill="currentColor" />
				</svg>
				<span class="brand-name">Onaz</span>
			</a>
			<p class="footer-tagline">{site.tagline}</p>
		</div>

		<div class="footer-col">
			<p class="footer-title">Libraries</p>
			<ul class="footer-links">
				{#each libraries as lib}
					<li><a href={lib.home}>{lib.name}</a></li>
				{/each}
			</ul>
		</div>

		<div class="footer-col">
			<p class="footer-title">Documentation</p>
			<ul class="footer-links">
				<li><a href="/docs">Overview</a></li>
				<li><a href="/docs/quickstart">Quickstart</a></li>
				<li><a href="/docs/paradigm">Paradigm</a></li>
				<li><a href="/docs/reference/benchmarks">Benchmarks</a></li>
				<li><a href="/packages">All packages</a></li>
			</ul>
		</div>

		<div class="footer-col">
			<p class="footer-title">Resources</p>
			<ul class="footer-links">
				<li><a href="/llms.txt">llms.txt</a></li>
				<li><a href="/llms-full.txt">llms-full.txt</a></li>
				<li><a href={site.repo_url} target="_blank" rel="noopener noreferrer">GitHub repository</a></li>
				<li><span>License: {site.license}</span></li>
			</ul>
		</div>
	</div>
</footer>
