<script lang="ts">
	import { sections } from '$lib/docs';
	import Icon from './Icon.svelte';
	import SidebarNode from './SidebarNode.svelte';

	let { activeKey, onnavigate }: { activeKey: string; onnavigate?: () => void } = $props();
</script>

<nav class="docs-sidebar sidebar-nav" aria-label="Documentation">
	{#each sections as section (section.id)}
		<div>
			<div class="sidebar-section-title">{section.title}</div>
			<ul class="sidebar-list">
				{#each section.pages as page (page.key)}
					<SidebarNode {page} {activeKey} {onnavigate} />
				{/each}
			</ul>
		</div>
	{/each}

	<div class="sidebar-extra">
		<a href="/packages" onclick={() => onnavigate?.()}>All packages <Icon name="arrow-right" size={13} /></a>
		<a href="/llms.txt" onclick={() => onnavigate?.()}>llms.txt</a>
	</div>
</nav>
