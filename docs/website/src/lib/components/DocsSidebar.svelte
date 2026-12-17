<script lang="ts">
	import { sections, pageHref } from '$lib/docs';
	import Icon from './Icon.svelte';

	let { activeKey, onnavigate }: { activeKey: string; onnavigate?: () => void } = $props();
</script>

<nav class="docs-sidebar sidebar-nav" aria-label="Documentation">
	{#each sections as section}
		<div>
			<div class="sidebar-section-title">{section.title}</div>
			<ul class="sidebar-list">
				{#each section.pages as page}
					<li>
						<a
							class="sidebar-link"
							class:active={page.key === activeKey}
							href={pageHref(page)}
							aria-current={page.key === activeKey ? 'page' : undefined}
							onclick={() => onnavigate?.()}
						>
							{page.title}
						</a>
					</li>
				{/each}
			</ul>
		</div>
	{/each}

	<div class="sidebar-extra">
		<a href="/packages" onclick={() => onnavigate?.()}>All packages <Icon name="arrow-right" size={13} /></a>
		<a href="/llms.txt" onclick={() => onnavigate?.()}>llms.txt</a>
	</div>
</nav>
