<script lang="ts">
	import DocArticle from '#lib/components/DocArticle.svelte';
	import DocsLayout from '#lib/components/DocsLayout.svelte';
	import RedirectPage from '#lib/components/RedirectPage.svelte';
	import { pageToMarkdown } from '#lib/markdown.ts';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	const repoBase = $derived(data.siteData.site.repo_url.replace(/\/$/, ''));
	const editHref = $derived(data.page ? `${repoBase}/blob/main/${data.page.source}` : '');
	const copyText = $derived(data.page ? pageToMarkdown(data.page) : '');
</script>

{#if data.kind === 'redirect' && data.redirectTo}
	<RedirectPage
		to={data.redirectTo}
		absoluteTo={`${data.siteData.site.base_url.replace(/\/$/, '')}${data.redirectTo}`}
	/>
{:else if data.page}
	<DocsLayout
		part={data.lib}
		menu={data.menu}
		currentPath={data.page.path}
		toc={data.page.toc}
		editHref={editHref}
		copyText={copyText}
	>
		<DocArticle page={data.page} {editHref} />
	</DocsLayout>
{/if}
