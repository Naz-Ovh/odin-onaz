<script lang="ts">
	import { page } from '$app/state';
	import {
		packageGroups,
		packages,
		pkgRel,
		pkgUrl,
		getPackageGroup,
		totalPackages,
		site
	} from '$lib/docs';
	import CopyButton from '$lib/components/CopyButton.svelte';
	import Icon from '$lib/components/Icon.svelte';

	let query = $state('');
	let activeGroup = $state('all');
	let wasmOnly = $state(false);
	let platformFilter = $state('any');

	const platformOptions = [
		{ id: 'any', label: 'All platforms' },
		{ id: 'linux', label: 'Linux' },
		{ id: 'windows', label: 'Windows' },
		{ id: 'darwin', label: 'macOS' }
	];

	const wasmSafeCount = packages.filter((pkg) => pkg.wasm_safe).length;

	$effect(() => {
		const groupParam = page.url.searchParams.get('group');
		if (groupParam && packageGroups.some((group) => group.id === groupParam)) {
			activeGroup = groupParam;
		}
	});

	function platformLabel(value: string): string {
		switch (value) {
			case 'linux':
				return 'Linux';
			case 'windows':
				return 'Windows';
			case 'darwin':
				return 'macOS';
			case 'wasm':
				return 'WASM';
			default:
				return value;
		}
	}

	const filtered = $derived.by(() => {
		const q = query.trim().toLowerCase();
		const terms = q.split(/\s+/).filter(Boolean);
		return packages.filter((pkg) => {
			if (activeGroup !== 'all' && getPackageGroup(pkg)?.id !== activeGroup) return false;
			if (wasmOnly && !pkg.wasm_safe) return false;
			if (platformFilter === 'linux' && !pkg.platforms.includes('linux')) return false;
			if (platformFilter === 'windows' && !pkg.platforms.includes('windows')) return false;
			if (platformFilter === 'darwin' && !pkg.platforms.includes('darwin')) return false;
			if (terms.length) {
				const haystack = [
					pkg.name,
					pkg.import_path,
					pkg.path,
					pkg.brief,
					pkg.status,
					...pkg.highlights,
					...pkg.platforms,
					...pkg.depends
				]
					.join(' ')
					.toLowerCase();
				if (!terms.every((term) => haystack.includes(term))) return false;
			}
			return true;
		});
	});

	const hasActiveFilters = $derived(
		query.trim() !== '' || activeGroup !== 'all' || wasmOnly || platformFilter !== 'any'
	);

	function resetFilters() {
		query = '';
		activeGroup = 'all';
		wasmOnly = false;
		platformFilter = 'any';
	}
</script>

<svelte:head>
	<title>Packages · Onaz</title>
	<meta name="description" content={'Browse all ' + totalPackages + ' Onaz packages: ' + site.tagline} />
</svelte:head>

<div class="container packages-page">
	<header class="page-head">
		<h1 class="page-title">Packages</h1>
		<p class="page-lead">
			Browse all {totalPackages} independent packages across {packageGroups.length} areas. Every package is importable
			through the <code class="inline-code">onaz:</code> collection, with caller-owned storage and no hidden runtime.
		</p>
	</header>

	<div class="catalog-controls">
		<label class="search-field">
			<Icon name="search" size={17} />
			<span class="sr-only">Filter packages</span>
			<input
				type="search"
				bind:value={query}
				placeholder={'Search ' + totalPackages + ' packages by name, import path, or capability'}
				autocomplete="off"
				spellcheck="false"
			/>
		</label>

		<div class="filter-row">
			<div class="group-tabs" role="group" aria-label="Filter by package group">
				<button
					type="button"
					class="group-tab"
					aria-pressed={activeGroup === 'all'}
					onclick={() => (activeGroup = 'all')}
				>
					All
					<span class="count">{totalPackages}</span>
				</button>
				{#each packageGroups as group}
					<button
						type="button"
						class="group-tab"
						aria-pressed={activeGroup === group.id}
						onclick={() => (activeGroup = group.id)}
					>
						{group.title}
						<span class="count">{group.packages.length}</span>
					</button>
				{/each}
			</div>

			<label class="switch">
				<input type="checkbox" bind:checked={wasmOnly} />
				<span class="switch-track" aria-hidden="true"></span>
				<span class="switch-label">WASM-safe only ({wasmSafeCount})</span>
			</label>
		</div>

		<div class="platform-filters" role="group" aria-label="Filter by platform">
			<span class="filter-label">Platform</span>
			{#each platformOptions as option}
				<button
					type="button"
					class="platform-chip"
					aria-pressed={platformFilter === option.id}
					onclick={() => (platformFilter = option.id)}
				>
					{option.label}
				</button>
			{/each}
		</div>
	</div>

	<div class="catalog-meta">
		<span>{filtered.length} of {totalPackages} packages</span>
		{#if hasActiveFilters}
			<button type="button" class="btn btn-secondary btn-sm" onclick={resetFilters}>Reset filters</button>
		{/if}
	</div>

	{#if filtered.length}
		<div class="package-grid">
			{#each filtered as pkg}
				<article class="package-card">
					<h2 class="package-name">
						<a href={pkgUrl(pkg)}>{pkgRel(pkg)}</a>
					</h2>

					<div class="package-import-row">
						<code>import "{pkg.import_path}"</code>
						<CopyButton
							text={'import "' + pkg.import_path + '"'}
							label="Copy import statement"
						/>
					</div>

					<p class="package-brief">{pkg.brief}</p>

					<div class="package-badges">
						<span class="badge">{pkg.status}</span>
						{#if pkg.wasm_safe}
							<span class="badge badge-accent">WASM-safe</span>
						{/if}
						{#each pkg.platforms as platformName}
							<span class="badge badge-mono">{platformLabel(platformName)}</span>
						{/each}
					</div>

					<div class="package-card-foot">
						<span class="package-path">{pkg.path}</span>
						<a class="package-link" href={pkgUrl(pkg)}>
							View package
							<Icon name="arrow-right" size={13} />
						</a>
					</div>
				</article>
			{/each}
		</div>
	{:else}
		<div class="empty-state">
			<h2>No packages match these filters</h2>
			<p>Try a different search term or clear the group, platform, and WASM filters.</p>
			<button type="button" class="btn btn-secondary btn-sm" onclick={resetFilters}>Reset filters</button>
		</div>
	{/if}
</div>
