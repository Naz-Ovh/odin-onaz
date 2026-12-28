<script lang="ts">
	import { onMount } from 'svelte';
	import type { MenuData, MenuItem } from '#lib/data.ts';
	import { containsPath, packageRoute, referenceHome } from '#lib/data.ts';
	import { inlinePlain } from '#lib/inline.ts';

	let {
		menu,
		currentPath,
		part,
		restore = true,
		onnavigate
	}: {
		menu: MenuData;
		currentPath: string;
		part: string;
		restore?: boolean;
		onnavigate?: () => void;
	} = $props();

	let navEl: HTMLElement | undefined = $state();
	const storageKey = $derived(`onaz-sidebar:${part}`);

	onMount(() => {
		if (!navEl || !restore) return;
		let saved: string | null = null;
		try {
			saved = sessionStorage.getItem(`onaz-sidebar:${part}`);
		} catch {
			saved = null;
		}
		if (saved !== null) {
			navEl.scrollTop = Number(saved) || 0;
		} else {
			const active = navEl.querySelector<HTMLElement>('[aria-current="page"]');
			if (active) {
				const navRect = navEl.getBoundingClientRect();
				const activeRect = active.getBoundingClientRect();
				navEl.scrollTop += activeRect.top - navRect.top - navEl.clientHeight / 2 + activeRect.height / 2;
			}
		}
	});

	function onScroll() {
		if (!navEl || !restore) return;
		try {
			sessionStorage.setItem(storageKey, String(navEl.scrollTop));
		} catch {
			// Storage can be unavailable in private contexts.
		}
	}
</script>

{#snippet menuItem(item: MenuItem)}
	<li class="sidebar-item">
		<a
			class="sidebar-link"
			class:active={item.path === currentPath}
			class:branch-active={item.path !== currentPath && containsPath(item, currentPath)}
			href={item.path}
			aria-current={item.path === currentPath ? 'page' : undefined}
			onclick={() => onnavigate?.()}
		>
			{inlinePlain(item.title)}
		</a>
		{#if item.items?.length}
			<ul class="sidebar-children">
				{#each item.items as child (child.path)}
					{@render menuItem(child)}
				{/each}
			</ul>
		{/if}
	</li>
{/snippet}

<nav class="docs-sidebar sidebar-nav" aria-label="Documentation" bind:this={navEl} onscroll={onScroll}>
	{#each menu.menu as section (section.title)}
		<div class="sidebar-section">
			<p class="sidebar-section-title">{inlinePlain(section.title)}</p>
			<ul class="sidebar-list">
				{#each section.items as item (item.path)}
					{@render menuItem(item)}
				{/each}
			</ul>
		</div>
	{/each}

	<div class="sidebar-section">
		<p class="sidebar-section-title">Reference</p>
		<ul class="sidebar-list">
			{#if part === 'docs'}
				<li class="sidebar-item">
					<a
						class="sidebar-link"
						class:active={currentPath === '/docs/reference'}
						href="/docs/reference"
						aria-current={currentPath === '/docs/reference' ? 'page' : undefined}
						onclick={() => onnavigate?.()}
					>
						All packages
					</a>
				</li>
			{:else}
				{#each menu.packages as pkg (pkg.import)}
					{@const route = packageRoute(part, pkg.import)}
					<li class="sidebar-item">
						<a
							class="sidebar-link"
							class:active={route === currentPath}
							href={route}
							aria-current={route === currentPath ? 'page' : undefined}
							onclick={() => onnavigate?.()}
						>
							{inlinePlain(pkg.title)}
						</a>
					</li>
				{/each}
			{/if}
			<li class="sidebar-item">
				<a class="sidebar-link" href={referenceHome(part)} onclick={() => onnavigate?.()}>
					Reference index
				</a>
			</li>
		</ul>
	</div>
</nav>
