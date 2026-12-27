<script lang="ts">
	import DocsLayout from '$lib/components/DocsLayout.svelte';
	import { packageRoute } from '$lib/data';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
	const currentPath = $derived(`/${data.lib}/docs/reference`);
</script>

<svelte:head>
	<title>{data.menu.name} reference · Onaz Docs</title>
	<meta name="description" content={`Reference of ${data.menu.name} packages.`} />
</svelte:head>

<DocsLayout part={data.lib} menu={data.menu} currentPath={currentPath}>
	<article>
		<header class="doc-header">
			<h1>Reference</h1>
			<p class="doc-brief">{data.menu.tagline}</p>
		</header>
		<ul class="link-list">
			{#each data.menu.packages as pkg}
				<li>
					<a href={packageRoute(data.lib, pkg.import)}><code>{pkg.import}</code></a>
					<span> — {pkg.title}</span>
				</li>
			{/each}
		</ul>
	</article>
</DocsLayout>
