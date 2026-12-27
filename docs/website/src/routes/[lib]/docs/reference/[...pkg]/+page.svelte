<script lang="ts">
	import RedirectPage from '$lib/components/RedirectPage.svelte';
	import ReferencePage from '$lib/components/ReferencePage.svelte';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
	const currentPath = $derived(`/${data.lib}/docs/reference/${data.reference?.import.replace(/^onaz:/, '') ?? ''}`);
</script>

{#if data.kind === 'redirect' && data.redirectTo}
	<RedirectPage
		to={data.redirectTo}
		absoluteTo={`${data.siteData.site.base_url.replace(/\/$/, '')}${data.redirectTo}`}
	/>
{:else if data.reference}
	<ReferencePage
		reference={data.reference}
		part={data.lib}
		menu={data.menu}
		currentPath={currentPath}
		repoUrl={data.siteData.site.repo_url}
	/>
{/if}
