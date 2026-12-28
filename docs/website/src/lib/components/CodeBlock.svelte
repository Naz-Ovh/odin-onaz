<script lang="ts">
	import { escapeHtml } from '#lib/inline.ts';
	import CopyButton from './CopyButton.svelte';

	let {
		code,
		lang = 'text',
		title = '',
		titleHtml = '',
		html = '',
		chrome = true
	}: { code: string; lang?: string; title?: string; titleHtml?: string; html?: string; chrome?: boolean } = $props();
</script>

<div class="code-block">
	{#if chrome}
		<div class="code-head">
			<div class="code-head-info">
				{#if title}
					<span class="code-title">{@html titleHtml || escapeHtml(title)}</span>
				{/if}
				<span class="code-lang">{lang || 'text'}</span>
			</div>
			<CopyButton text={code} label="Copy code" />
		</div>
	{/if}
	<pre><code>{@html html || escapeHtml(code)}</code></pre>
</div>
