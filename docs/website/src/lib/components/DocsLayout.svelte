<script lang="ts">
	import { onMount } from 'svelte';
	import type { Snippet } from 'svelte';
	import type { MenuData, TocEntry } from '#lib/data.ts';
	import DocsSidebar from './DocsSidebar.svelte';
	import PageActions from './PageActions.svelte';
	import DocsToc from './DocsToc.svelte';
	import Icon from './Icon.svelte';
	import SymbolPopover from './SymbolPopover.svelte';

	let {
		part,
		menu,
		currentPath,
		toc = [],
		editHref = '',
		copyText = '',
		copyLabel = 'Copy for AI',
		children
	}: {
		part: string;
		menu: MenuData;
		currentPath: string;
		toc?: TocEntry[];
		editHref?: string;
		copyText?: string;
		copyLabel?: string;
		children: Snippet;
	} = $props();

	let drawerOpen = $state(false);
	let flashTimer: ReturnType<typeof setTimeout> | undefined;

	// Marks the element named by the URL hash for a moment (search symbol hits).
	function flashHash() {
		const id = decodeURIComponent(location.hash.slice(1));
		if (!id) return;
		const el = document.getElementById(id);
		if (!el) return;
		const details = el.closest('details');
		if (details instanceof HTMLDetailsElement) details.open = true;
		el.classList.add('anchor-flash');
		clearTimeout(flashTimer);
		flashTimer = setTimeout(() => el.classList.remove('anchor-flash'), 1800);
	}

	onMount(flashHash);
</script>

<svelte:window onhashchange={flashHash} />

<div class="docs-shell">
	<div class="docs-grid">
		<aside class="docs-sidebar-col" aria-label="Documentation navigation">
			<DocsSidebar {menu} {currentPath} {part} />
		</aside>

		<div class="docs-main">
			<button
				type="button"
				class="docs-mobile-toggle"
				aria-expanded={drawerOpen}
				aria-controls="docs-mobile-drawer"
				onclick={() => (drawerOpen = true)}
			>
				<Icon name="menu" size={16} /> Menu
			</button>

			{@render children()}
		</div>

		<aside class="docs-toc-col" aria-label="On this page">
			{#if toc.length}
				<DocsToc {toc} />
			{/if}
			<PageActions {copyText} {editHref} {copyLabel} class="toc-actions" />
		</aside>
	</div>
</div>

<SymbolPopover {part} />

{#if drawerOpen}
	<button
		type="button"
		class="docs-drawer-overlay"
		aria-label="Close navigation"
		onclick={() => (drawerOpen = false)}
	></button>
	<aside class="docs-drawer-panel" id="docs-mobile-drawer" aria-label="Documentation navigation">
		<div class="docs-drawer-head">
			<span>{menu.name}</span>
			<button type="button" class="icon-btn" aria-label="Close navigation" onclick={() => (drawerOpen = false)}>
				<Icon name="close" size={16} />
			</button>
		</div>
		<DocsSidebar {menu} {currentPath} {part} restore={false} onnavigate={() => (drawerOpen = false)} />
	</aside>
{/if}
