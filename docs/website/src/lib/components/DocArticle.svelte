<script lang="ts">
	import type { PageData } from '#lib/data.ts';
	import { inlinePlain } from '#lib/inline.ts';
	import { pageToMarkdown } from '#lib/markdown.ts';
	import BlockRenderer from './BlockRenderer.svelte';
	import Icon from './Icon.svelte';
	import PageActions from './PageActions.svelte';

	let { page, editHref = '' }: { page: PageData; editHref?: string } = $props();
</script>

<svelte:head>
	<title>{inlinePlain(page.title)} · Onaz Docs</title>
	<meta name="description" content={inlinePlain(page.brief)} />
</svelte:head>

<article>
	<header class="doc-header">
		<h1>{page.title}</h1>
		{#if page.brief}
			<p class="doc-brief">{@html page.briefHtml ?? page.brief}</p>
		{/if}
	</header>

	<PageActions copyText={pageToMarkdown(page)} {editHref} class="docs-mobile-actions" />

	<div class="doc-body prose">
		{#each page.blocks as block, index (index)}
			<BlockRenderer {block} />
		{/each}
	</div>

	{#if page.see.length}
		<section class="doc-see" aria-labelledby="see-also-title">
			<h2 class="doc-see-title" id="see-also-title">See also</h2>
			<ul class="see-links">
				{#each page.see as related (related.path)}
					<li><a class="see-link" href={related.path}>{related.title} <Icon name="arrow-right" size={13} /></a></li>
				{/each}
			</ul>
		</section>
	{/if}

	<nav class="doc-pager" aria-label="Page navigation">
		{#if page.prev}
			<a class="pager-link" href={page.prev.path}>
				<span class="pager-dir"><Icon name="arrow-left" size={13} /> Previous</span>
				<span class="pager-title">{page.prev.title}</span>
			</a>
		{:else}
			<span class="pager-spacer" aria-hidden="true"></span>
		{/if}
		{#if page.next}
			<a class="pager-link next" href={page.next.path}>
				<span class="pager-dir">Next <Icon name="arrow-right" size={13} /></span>
				<span class="pager-title">{page.next.title}</span>
			</a>
		{:else}
			<span class="pager-spacer" aria-hidden="true"></span>
		{/if}
	</nav>
</article>
