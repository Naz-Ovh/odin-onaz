<script lang="ts">
	import DocsLayout from '#lib/components/DocsLayout.svelte';
	import LinkCards from '#lib/components/LinkCards.svelte';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
</script>

<svelte:head>
	<title>{data.menu.name} docs · Onaz Docs</title>
	<meta name="description" content={data.menu.tagline} />
</svelte:head>

<DocsLayout part={data.lib} menu={data.menu} currentPath={`/${data.lib}/docs`}>
	<article>
		<header class="doc-header">
			<h1>{data.menu.name} docs</h1>
			<p class="doc-brief">{data.menu.tagline}</p>
		</header>
		{#each data.sections as section, index}
			<section class="index-section">
				<h2>{section.title}</h2>
				<LinkCards items={section.cards} lead={index === 0 && section.cards.length > 1} />
			</section>
		{/each}
	</article>
</DocsLayout>
