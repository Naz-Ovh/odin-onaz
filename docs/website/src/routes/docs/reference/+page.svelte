<script lang="ts">
	import DocsLayout from '$lib/components/DocsLayout.svelte';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
</script>

<svelte:head>
	<title>Reference · Onaz Docs</title>
	<meta name="description" content="Reference pages and packages of the general docs." />
</svelte:head>

<DocsLayout part="docs" menu={data.menu} currentPath="/docs/reference">
	<article>
		<header class="doc-header">
			<h1>Reference</h1>
			<p class="doc-brief">Packages and reference pages of the general part.</p>
		</header>

		{#if data.referencePages.length}
			<section class="index-section">
				<h2>Pages</h2>
				<ul class="link-list">
					{#each data.referencePages as page}
						<li><a href={page.path}>{page.title}</a></li>
					{/each}
				</ul>
			</section>
		{/if}

		<section class="index-section">
			<h2>Packages</h2>
			<ul class="link-list">
				{#each data.packages as pkg}
					<li>
						<a href={pkg.path}><code>{pkg.import}</code></a>
						{#if pkg.brief}<span> — {pkg.brief}</span>{/if}
					</li>
				{/each}
			</ul>
		</section>
	</article>
</DocsLayout>
