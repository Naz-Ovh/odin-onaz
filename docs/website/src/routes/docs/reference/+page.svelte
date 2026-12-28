<script lang="ts">
	import DocsLayout from '#lib/components/DocsLayout.svelte';
	import LinkCards from '#lib/components/LinkCards.svelte';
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
				<LinkCards items={data.referencePages.map((page) => ({ title: page.title, href: page.path, brief: page.brief }))} />
			</section>
		{/if}

		<section class="index-section">
			<h2>Packages</h2>
			<LinkCards items={data.packages.map((pkg) => ({ title: pkg.import, href: pkg.path, brief: pkg.brief, mono: true }))} />
		</section>
	</article>
</DocsLayout>
