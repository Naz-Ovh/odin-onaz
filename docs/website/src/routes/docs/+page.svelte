<script lang="ts">
	import DocsLayout from '$lib/components/DocsLayout.svelte';
	import { getPageByKey } from '$lib/docs';
	import type { Page } from '$lib/docs';

	const overview = getPageByKey('overview') as Page;
</script>

<DocsLayout page={overview} />
