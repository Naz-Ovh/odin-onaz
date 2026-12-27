<script lang="ts">
	import RedirectPage from '$lib/components/RedirectPage.svelte';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
</script>

<RedirectPage
	to={data.redirectTo}
	absoluteTo={`${data.siteData.site.base_url.replace(/\/$/, '')}${data.redirectTo}`}
/>
