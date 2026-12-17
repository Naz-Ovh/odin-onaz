<script lang="ts">
	import '$lib/styles/tokens.css';
	import '$lib/styles/base.css';
	import '$lib/styles/layout.css';
	import '$lib/styles/prose.css';
	import '$lib/styles/components.css';
	import SiteHeader from '$lib/components/SiteHeader.svelte';
	import SiteFooter from '$lib/components/SiteFooter.svelte';

	let { children } = $props();
</script>

<SiteHeader />

<main class="site-main">
	{@render children()}
</main>

<SiteFooter />
