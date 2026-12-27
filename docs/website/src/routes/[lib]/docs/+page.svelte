<script lang="ts">
	import DocsLayout from '$lib/components/DocsLayout.svelte';
	import type { MenuItem } from '$lib/data';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
</script>

<svelte:head>
	<title>{data.menu.name} docs · Onaz Docs</title>
	<meta name="description" content={data.menu.tagline} />
</svelte:head>

{#snippet indexItem(item: MenuItem)}
	<li>
		<a href={item.path}>{item.title}</a>
		{#if item.items?.length}
			<ul>
				{#each item.items as child}
					{@render indexItem(child)}
				{/each}
			</ul>
		{/if}
	</li>
{/snippet}

<DocsLayout part={data.lib} menu={data.menu} currentPath={`/${data.lib}/docs`}>
	<article>
		<header class="doc-header">
			<h1>{data.menu.name} docs</h1>
			<p class="doc-brief">{data.menu.tagline}</p>
		</header>
		{#each data.menu.menu as section}
			<section class="index-section">
				<h2>{section.title}</h2>
				<ul class="link-list">
					{#each section.items as item}
						{@render indexItem(item)}
					{/each}
				</ul>
			</section>
		{/each}
	</article>
</DocsLayout>
