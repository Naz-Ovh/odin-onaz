<script lang="ts">
	import CopyButton from './CopyButton.svelte';

	let {
		copyText = '',
		editHref = '',
		copyLabel = 'Copy for AI',
		class: className = ''
	}: { copyText?: string; editHref?: string; copyLabel?: string; class?: string } = $props();
</script>

{#if copyText || editHref}
	<div class="page-actions {className}">
		{#if copyText}
			<CopyButton text={copyText} label="Copy page as Markdown for AI" textLabel={copyLabel} />
		{/if}
		{#if editHref}
			<a href={editHref} target="_blank" rel="noopener noreferrer">Edit page</a>
		{/if}
	</div>
{/if}
