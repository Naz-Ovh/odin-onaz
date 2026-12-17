<script lang="ts">
	import type { DoDontItem } from '$lib/docs';
	import { renderInline } from '$lib/inline';
	import CodeBlock from './CodeBlock.svelte';
	import Icon from './Icon.svelte';

	let { items }: { items: DoDontItem[] } = $props();
</script>

<div class="dodont-list">
	{#each items as item}
		<div class="dodont-item">
			<div class="dodont-title">{item.title}</div>
			{#if item.note}
				<p class="dodont-note">{@html renderInline(item.note)}</p>
			{/if}
			<div class="dodont-grid">
				<div class="dodont-panel do">
					<div class="dodont-panel-head"><Icon name="check" size={14} /> Do</div>
					<CodeBlock code={item.do_code} lang={item.lang} chrome={false} />
				</div>
				<div class="dodont-panel dont">
					<div class="dodont-panel-head"><Icon name="close" size={14} /> Don't</div>
					<CodeBlock code={item.dont_code} lang={item.lang} chrome={false} />
				</div>
			</div>
		</div>
	{/each}
</div>
