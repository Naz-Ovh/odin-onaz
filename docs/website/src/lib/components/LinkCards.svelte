<script lang="ts">
	import Icon from './Icon.svelte';
	import type { LinkCard } from '#lib/data.ts';

	// lead shows the first card over the full width, as the place to begin.
	let { items, lead = false }: { items: LinkCard[]; lead?: boolean } = $props();
</script>

{#snippet content(item: LinkCard)}
	<span class="link-card-title" class:mono={item.mono}>
		{item.title}
		{#if item.href}<Icon name="arrow-right" size={16} />{/if}
	</span>
	{#if item.brief}<span class="link-card-brief">{item.brief}</span>{/if}
{/snippet}

<ul class="link-cards">
	{#each items as item, index}
		<li class:lead={lead && index === 0}>
			{#if item.href}
				<a class="link-card" href={item.href}>{@render content(item)}</a>
			{:else}
				<div class="link-card">{@render content(item)}</div>
			{/if}
		</li>
	{/each}
</ul>
