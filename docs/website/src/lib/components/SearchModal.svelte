<script lang="ts">
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import { searchEntries, searchEntryHref, searchEntryPath } from '$lib/docs';
	import type { SearchEntry } from '$lib/docs';
	import Icon from './Icon.svelte';

	interface Result {
		entry: SearchEntry;
		href: string;
		pathLabel: string;
	}

	let { open = $bindable(false) }: { open?: boolean } = $props();
	let query = $state('');
	let activeIndex = $state(0);
	let inputEl: HTMLInputElement | undefined = $state();
	let resultsEl: HTMLDivElement | undefined = $state();

	function buildResults(entries: SearchEntry[]): Result[] {
		return entries.map((entry) => ({
			entry,
			href: searchEntryHref(entry),
			pathLabel: searchEntryPath(entry)
		}));
	}

	const allResults = buildResults(searchEntries);

	const results = $derived.by(() => {
		const q = query.trim().toLowerCase();
		if (!q) return allResults;
		const terms = q.split(/\s+/).filter(Boolean);
		const scored: { result: Result; score: number }[] = [];
		for (const result of allResults) {
			const { entry } = result;
			const haystack = [entry.title, entry.id, entry.path, entry.brief, entry.section, ...entry.keywords]
				.join(' ')
				.toLowerCase();
			if (!terms.every((term) => haystack.includes(term))) continue;
			let score = 0;
			const title = entry.title.toLowerCase();
			if (title === q) score += 100;
			if (title.startsWith(q)) score += 50;
			if (title.includes(q)) score += 25;
			if (entry.id.toLowerCase().includes(q)) score += 15;
			if (entry.kind === 'page') score += 5;
			scored.push({ result, score });
		}
		scored.sort((a, b) => b.score - a.score);
		return scored.map((item) => item.result);
	});

	const activeResult = $derived(results[Math.min(activeIndex, results.length - 1)] ?? null);

	$effect(() => {
		if (open) {
			query = '';
			activeIndex = 0;
			tick().then(() => inputEl?.focus());
		}
	});

	$effect(() => {
		if (!open) return;
		const previous = document.body.style.overflow;
		document.body.style.overflow = 'hidden';
		return () => {
			document.body.style.overflow = previous;
		};
	});

	function close() {
		open = false;
	}

	function scrollActive() {
		tick().then(() => {
			const element = resultsEl?.querySelector<HTMLElement>('.search-result.active');
			element?.scrollIntoView({ block: 'nearest' });
		});
	}

	function go(result: Result) {
		open = false;
		goto(result.href);
	}

	function onInput(event: Event) {
		query = (event.currentTarget as HTMLInputElement).value;
		activeIndex = 0;
	}

	function onKeydown(event: KeyboardEvent) {
		if (event.key === 'Escape') {
			event.preventDefault();
			close();
			return;
		}
		if (event.key === 'ArrowDown') {
			event.preventDefault();
			if (results.length) {
				activeIndex = (Math.min(activeIndex, results.length - 1) + 1) % results.length;
				scrollActive();
			}
			return;
		}
		if (event.key === 'ArrowUp') {
			event.preventDefault();
			if (results.length) {
				activeIndex = (Math.min(activeIndex, results.length - 1) - 1 + results.length) % results.length;
				scrollActive();
			}
			return;
		}
		if (event.key === 'Enter') {
			event.preventDefault();
			if (activeResult) go(activeResult);
		}
	}
</script>

{#if open}
	<div class="search-root">
		<button type="button" class="search-backdrop" aria-label="Close search" onclick={close}></button>
		<div
			class="search-dialog"
			role="dialog"
			aria-modal="true"
			aria-label="Search documentation and packages"
			tabindex="-1"
			onkeydown={onKeydown}
		>
			<div class="search-input-row">
				<Icon name="search" size={17} />
				<input
					bind:this={inputEl}
					type="text"
					value={query}
					oninput={onInput}
					placeholder="Search pages and 91 packages"
					aria-label="Search query"
					autocomplete="off"
					spellcheck="false"
				/>
				<span class="search-close-hint">Esc</span>
			</div>

			{#if results.length}
				<div class="search-results" bind:this={resultsEl}>
					{#each results as result, index}
						<a
							class="search-result"
							class:active={index === activeIndex}
							href={result.href}
							onclick={close}
							onmouseenter={() => (activeIndex = index)}
						>
							<span class="search-result-top">
								<span class="search-kind">{result.entry.kind === 'package' ? 'Package' : 'Page'}</span>
								<span class="search-result-title">{result.entry.title}</span>
								<span class="search-result-path">{result.pathLabel}</span>
							</span>
							<span class="search-result-brief">{result.entry.brief}</span>
						</a>
					{/each}
				</div>
			{:else}
				<div class="search-empty">No results for “{query}”. Try a package name or a page key.</div>
			{/if}

			<div class="search-footer">
				<span class="search-hint"><kbd>↑</kbd><kbd>↓</kbd> Navigate</span>
				<span class="search-hint"><kbd>Enter</kbd> Open</span>
				<span class="search-hint"><kbd>Esc</kbd> Close</span>
				<span class="search-footer-count">{results.length} results</span>
			</div>
		</div>
	</div>
{/if}
