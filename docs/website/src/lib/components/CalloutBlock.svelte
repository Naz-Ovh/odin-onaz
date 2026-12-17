<script lang="ts">
	import type { CalloutBlockData } from '$lib/docs';
	import { renderInline } from '$lib/inline';
	import Icon from './Icon.svelte';

	let { block }: { block: CalloutBlockData } = $props();

	const icon = $derived(block.kind === 'warn' ? 'warning' : block.kind === 'tip' ? 'tip' : 'info');
</script>

<div class="callout callout-{block.kind}" role="note">
	<span class="callout-icon"><Icon name={icon} size={17} /></span>
	<div class="callout-content">
		{#if block.title}
			<div class="callout-title">{block.title}</div>
		{/if}
		<p class="callout-body">{@html renderInline(block.body)}</p>
	</div>
</div>
