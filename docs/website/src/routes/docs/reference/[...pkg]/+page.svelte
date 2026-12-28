<script lang="ts">
	import DocArticle from '#lib/components/DocArticle.svelte';
	import DocsLayout from '#lib/components/DocsLayout.svelte';
	import RedirectPage from '#lib/components/RedirectPage.svelte';
	import ReferencePage from '#lib/components/ReferencePage.svelte';
	import { pageToMarkdown } from '#lib/markdown.ts';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
	const editHref = $derived(
		data.page
			? `${data.siteData.site.repo_url.replace(/\/$/, '')}/blob/main/${data.page.source}`
			: ''
	);
</script>

{#if data.kind === 'redirect' && data.redirectTo}
	<RedirectPage
		to={data.redirectTo}
		absoluteTo={`${data.siteData.site.base_url.replace(/\/$/, '')}${data.redirectTo}`}
	/>
{:else if data.kind === 'reference' && data.reference}
	<ReferencePage
		reference={data.reference}
		part="docs"
		menu={data.menu}
		currentPath={`/docs/reference/${data.reference.import.replace(/^onaz:/, '')}`}
		repoUrl={data.siteData.site.repo_url}
	/>
{:else if data.page}
	<DocsLayout
		part="docs"
		menu={data.menu}
		currentPath={data.page.path}
		toc={data.page.toc}
		editHref={editHref}
		copyText={pageToMarkdown(data.page)}
	>
		<DocArticle page={data.page} {editHref} />
	</DocsLayout>
{/if}
