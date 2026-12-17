<script lang="ts">
	import { highlightCode } from '$lib/highlight';
	import CopyButton from './CopyButton.svelte';

	let {
		code,
		lang = 'text',
		title = '',
		chrome = true
	}: { code: string; lang?: string; title?: string; chrome?: boolean } = $props();

	const html = $derived(highlightCode(code, lang));
</script>

<div class="code-block">
	{#if chrome}
		<div class="code-head">
			<div class="code-head-info">
				{#if title}
					<span class="code-title">{title}</span>
				{/if}
				<span class="code-lang">{lang || 'text'}</span>
			</div>
			<CopyButton text={code} label="Copy code" />
		</div>
	{/if}
	<pre><code>{@html html}</code></pre>
</div>
