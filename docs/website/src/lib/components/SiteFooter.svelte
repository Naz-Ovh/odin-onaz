<script lang="ts">
	import { site } from '$lib/docs';
</script>

<footer class="site-footer">
	<div class="container footer-grid">
		<div class="footer-brand">
			<a class="brand" href="/" aria-label="Onaz home">
				<svg class="brand-mark" viewBox="0 0 24 24" aria-hidden="true">
					<rect width="24" height="24" rx="4" fill="var(--accent)" />
					<path
						d="M12 4.8c3.97 0 7.2 3.23 7.2 7.2s-3.23 7.2-7.2 7.2-7.2-3.23-7.2-7.2 3.23-7.2 7.2-7.2Z"
						fill="none"
						stroke="var(--accent-text)"
						stroke-width="2.4"
					/>
					<circle cx="12" cy="12" r="1.7" fill="var(--accent-hover)" />
				</svg>
				<span class="brand-name">Onaz</span>
			</a>
			<p class="footer-tagline">{site.tagline}</p>
		</div>

		<div class="footer-col">
			<h2>Documentation</h2>
			<ul class="footer-links">
				<li><a href="/docs">Overview</a></li>
				<li><a href="/docs/quickstart">Quickstart</a></li>
				<li><a href="/docs/paradigm">Paradigm</a></li>
				<li><a href="/docs/reference/benchmarks">Benchmarks</a></li>
				<li><a href="/docs/reference/agents">AI and agents</a></li>
			</ul>
		</div>

		<div class="footer-col">
			<h2>Packages</h2>
			<ul class="footer-links">
				<li><a href="/packages">All packages</a></li>
				<li><a href="/packages?group=ui">User Interface</a></li>
				<li><a href="/packages?group=net">Networking</a></li>
				<li><a href="/packages?group=db">Databases</a></li>
				<li><a href="/packages?group=encoding_compress">Encoding and Compression</a></li>
			</ul>
		</div>

		<div class="footer-col">
			<h2>Resources</h2>
			<ul class="footer-links">
				<li><a href="/llms.txt">llms.txt</a></li>
				<li><a href="/llms-full.txt">llms-full.txt</a></li>
				<li><a href={site.repo_url} target="_blank" rel="noopener noreferrer">GitHub repository</a></li>
				<li><span>License: {site.license}</span></li>
			</ul>
		</div>
	</div>

	<div class="container footer-bottom">
		<span>© 2026 Onaz</span>
		<span>Released under the {site.license} license.</span>
	</div>
</footer>
