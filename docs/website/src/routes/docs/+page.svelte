<script lang="ts">
	import DocArticle from '#lib/components/DocArticle.svelte';
	import DocsLayout from '#lib/components/DocsLayout.svelte';
	import { pageToMarkdown } from '#lib/markdown.ts';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
	const editHref = $derived(
		`${data.siteData.site.repo_url.replace(/\/$/, '')}/blob/main/${data.page.source}`
	);
</script>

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
