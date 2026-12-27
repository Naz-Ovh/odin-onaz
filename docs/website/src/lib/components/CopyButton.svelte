<script lang="ts">
	import Icon from './Icon.svelte';

	let {
		text,
		label = 'Copy',
		class: className = '',
		textLabel = ''
	}: { text: string; label?: string; class?: string; textLabel?: string } = $props();
	let copied = $state(false);
	let timer: ReturnType<typeof setTimeout> | undefined;

	async function copy() {
		try {
			if (navigator.clipboard?.writeText) {
				await navigator.clipboard.writeText(text);
			} else {
				const area = document.createElement('textarea');
				area.value = text;
				area.setAttribute('readonly', '');
				area.style.position = 'fixed';
				area.style.opacity = '0';
				document.body.appendChild(area);
				area.select();
				document.execCommand('copy');
				area.remove();
			}
			copied = true;
			if (timer) clearTimeout(timer);
			timer = setTimeout(() => {
				copied = false;
			}, 1400);
		} catch {
			copied = false;
		}
	}

	$effect(() => () => {
		if (timer) clearTimeout(timer);
	});
</script>

{#if textLabel}
	<button
		type="button"
		class="btn-text {className}"
		class:copied
		onclick={copy}
		aria-label={copied ? 'Copied' : label}
	>
		<Icon name={copied ? 'check' : 'copy'} size={15} />
		<span>{copied ? 'Copied' : textLabel}</span>
	</button>
{:else}
	<button
		type="button"
		class="copy-btn {className}"
		class:copied
		onclick={copy}
		aria-label={copied ? 'Copied' : label}
		title={copied ? 'Copied' : label}
	>
		<Icon name={copied ? 'check' : 'copy'} size={15} />
	</button>
{/if}
