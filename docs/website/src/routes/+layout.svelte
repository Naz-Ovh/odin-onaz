<script lang="ts">
	import '#lib/styles/tokens.css';
	import '#lib/styles/base.css';
	import '#lib/styles/layout.css';
	import '#lib/styles/prose.css';
	import '#lib/styles/components.css';
	import '#lib/styles/cards.css';
	import SiteHeader from '#lib/components/SiteHeader.svelte';
	import SiteFooter from '#lib/components/SiteFooter.svelte';
	import type { LayoutProps } from './$types';

	let { data, children }: LayoutProps = $props();
</script>

<div class="app" data-accent={data.part}>
	<a class="skip-link" href="#main">Skip to text</a>
	<SiteHeader
		libraries={data.siteData.libraries}
		part={data.part}
		currentName={data.currentName}
		docsHref={data.docsHref}
		referenceHref={data.referenceHref}
		examplesHref={data.examplesHref}
	/>

	<main id="main" class="site-main">
		{@render children()}
	</main>

	<SiteFooter site={data.siteData.site} libraries={data.siteData.libraries} />
</div>
