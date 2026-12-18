<script lang="ts">
	import type { Page } from '$lib/docs';
	import { pageHasDescendant, pageHref } from '$lib/docs';
	import Icon from './Icon.svelte';
	import SidebarNode from './SidebarNode.svelte';

	let {
		page,
		activeKey,
		onnavigate
	}: { page: Page; activeKey: string; onnavigate?: () => void } = $props();

	const children = $derived(page.children ?? []);
	const hasChildren = $derived(children.length > 0);
	const active = $derived(page.key === activeKey);
	const autoExpand = $derived(hasChildren && pageHasDescendant(page, activeKey));
	const branchActive = $derived(autoExpand && !active);
	let override = $state<boolean | null>(null);
	let seenActiveKey = '';
	const expanded = $derived(override ?? autoExpand);
	const listId = $derived('sidebar-children-' + page.key.replace(/[^a-zA-Z0-9_-]/g, '-'));

	$effect(() => {
		if (activeKey !== seenActiveKey) {
			seenActiveKey = activeKey;
			override = null;
		}
	});

	function toggle() {
		override = !expanded;
	}

	function handleNavigate() {
		if (hasChildren) override = true;
		onnavigate?.();
	}
</script>

<li class="sidebar-item">
	<div class="sidebar-row">
		<a
			class="sidebar-link"
			class:active
			class:branch-active={branchActive}
			href={pageHref(page)}
			aria-current={active ? 'page' : undefined}
			onclick={handleNavigate}
		>
			{page.title}
		</a>
		{#if hasChildren}
			<button
				type="button"
				class="sidebar-toggle"
				aria-expanded={expanded}
				aria-controls={listId}
				aria-label={expanded ? `Collapse ${page.title}` : `Expand ${page.title}`}
				onclick={toggle}
			>
				<Icon name="chevron-right" size={13} />
			</button>
		{/if}
	</div>
	{#if hasChildren && expanded}
		<ul class="sidebar-children" id={listId}>
			{#each children as child (child.key)}
				<SidebarNode page={child} {activeKey} {onnavigate} />
			{/each}
		</ul>
	{/if}
</li>
