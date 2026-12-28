<script lang="ts">
	import type { Snippet } from 'svelte';
	import type { Block, TabsBlockData } from '#lib/data.ts';

	let {
		block,
		renderBlock
	}: { block: TabsBlockData; renderBlock: Snippet<[Block]> } = $props();

	let active = $state(0);
	const activeItem = $derived(block.items[active] ?? block.items[0]);
</script>

<div class="tabs">
	<div class="tabs-bar" role="group" aria-label="Tabbed content">
		{#each block.items as item, index}
			<button
				type="button"
				class="tab-btn"
				aria-pressed={active === index}
				onclick={() => (active = index)}
			>
				{item.label}
			</button>
		{/each}
	</div>
	{#if activeItem}
		<div class="tab-panel blocks-stack" role="region" aria-label={activeItem.label}>
			{#each activeItem.blocks as child}
				{@render renderBlock(child)}
			{/each}
		</div>
	{/if}
</div>
