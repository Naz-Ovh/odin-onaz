<script lang="ts">
	import DocsLayout from '$lib/components/DocsLayout.svelte';
	import { getPageBySlug } from '$lib/docs';

	let { data }: { data: { slug: string } } = $props();
	const page = $derived(getPageBySlug(data.slug));
</script>

{#if page}
	<DocsLayout {page} />
{:else}
	<div class="container packages-page">
		<h1 class="page-title">Page not found</h1>
		<p class="page-lead">That documentation page does not exist.</p>
		<p style="margin-top: 16px"><a class="btn btn-secondary" href="/docs">Back to docs</a></p>
	</div>
{/if}
