<script lang="ts">
	import Icon from '#lib/components/Icon.svelte';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	let query = $state('');

	const filtered = $derived.by(() => {
		const q = query.trim().toLowerCase();
		if (!q) return data.packages;
		return data.packages.filter((pkg) =>
			`${pkg.import} ${pkg.title} ${pkg.brief}`.toLowerCase().includes(q)
		);
	});

	// Group labels in display order: libraries first, then the general part.
	const groupLabels: Record<string, string> = {
		ono: 'ono',
		valo: 'valo',
		clio: 'clio',
		ui: 'ui',
		chain: 'chain',
		pack: 'pack',
		docs: 'General'
	};

	const groups = $derived.by(() => {
		const order = ['ono', 'valo', 'clio', 'ui', 'chain', 'pack', 'docs'];
		const map = new Map<string, typeof filtered>();
		for (const pkg of filtered) {
			const list = map.get(pkg.library) ?? [];
			list.push(pkg);
			map.set(pkg.library, list);
		}
		return order
			.filter((key) => map.has(key))
			.map((key) => ({ key, label: groupLabels[key] ?? key, items: map.get(key) ?? [] }));
	});
</script>

<svelte:head>
	<title>Packages · Onaz</title>
	<meta name="description" content="Browse all Onaz packages and their reference pages." />
</svelte:head>

<div class="container packages-page">
	<header class="page-head">
		<h1>Packages</h1>
		<p class="page-lead">
			Browse all {data.packages.length} independent packages. Every package is importable through the
			<code>onaz:</code> collection, with caller-owned storage and no hidden runtime.
		</p>
	</header>

	<div class="ref-filter packages-filter">
		<label for="packages-filter-input">Filter packages</label>
		<input
			id="packages-filter-input"
			type="search"
			placeholder="Filter by name or import path"
			bind:value={query}
			autocomplete="off"
			spellcheck="false"
		/>
	</div>

	<p class="catalog-meta">{filtered.length} of {data.packages.length} packages</p>

	{#if filtered.length}
		{#each groups as group}
			<section class="index-section">
				<h2>{group.label}</h2>
				<ul class="pkg-rows">
					{#each group.items as pkg}
						<li>
							<a href={pkg.path}><code>{pkg.import}</code></a>
							{#if pkg.brief}<span>{pkg.brief}</span>{/if}
							<Icon name="arrow-right" size={14} />
						</li>
					{/each}
				</ul>
			</section>
		{/each}
	{:else}
		<p class="empty-note">No packages match “{query}”.</p>
	{/if}
</div>
