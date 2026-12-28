<script lang="ts">
	import { tick } from 'svelte';
	import { goto } from '$app/navigation';
	import type { SearchShort } from '#lib/data.ts';
	import { renderInline } from '#lib/inline.ts';
	import Icon from './Icon.svelte';

	let {
		open = $bindable(false),
		part = ''
	}: { open?: boolean; part?: string } = $props();

	interface Result {
		entry: SearchShort;
		href: string;
	}

	let query = $state('');
	let activeIndex = $state(0);
	let inputEl: HTMLInputElement | undefined = $state();
	let resultsEl: HTMLDivElement | undefined = $state();
	let entries = $state<SearchShort[]>([]);
	let loaded = $state(false);
	let loadError = $state(false);

	// One cached list per part. A failed load is removed again, so the next open tries again.
	const cache = new Map<string, SearchShort[]>();

	function hrefFor(entry: SearchShort): string {
		if (entry.k === 'symbol') {
			const anchor = entry.t.slice(entry.t.lastIndexOf('.') + 1);
			return `${entry.p}#${anchor}`;
		}
		return entry.p;
	}

	async function loadEntries(): Promise<void> {
		const key = part || 'docs';
		const hit = cache.get(key);
		if (hit) {
			entries = hit;
			loaded = true;
			loadError = false;
			return;
		}
		loaded = false;
		loadError = false;
		try {
			const urls = ['/data/search.json'];
			if (part && part !== 'docs') urls.push(`/data/${part}/search.json`);
			const lists = await Promise.all(
				urls.map(async (url) => {
					const res = await fetch(url);
					if (!res.ok) throw new Error(url);
					return (await res.json()) as SearchShort[];
				})
			);
			const seen = new Set<string>();
			const merged: SearchShort[] = [];
			for (const rows of lists) {
				for (const row of rows) {
					const seenKey = `${hrefFor(row)}|${row.t}`;
					if (seen.has(seenKey)) continue;
					seen.add(seenKey);
					merged.push(row);
				}
			}
			cache.set(key, merged);
			if ((part || 'docs') !== key) return;
			entries = merged;
			loaded = true;
			loadError = false;
		} catch {
			cache.delete(key);
			if ((part || 'docs') !== key) return;
			entries = [];
			loaded = false;
			loadError = true;
		}
	}

	const results = $derived.by((): Result[] => {
		const q = query.trim().toLowerCase();
		if (!q) return entries.slice(0, 60).map((entry) => ({ entry, href: hrefFor(entry) }));
		const terms = q.split(/\s+/).filter(Boolean);
		const scored: { result: Result; score: number }[] = [];
		for (const entry of entries) {
			const haystack = `${entry.t} ${entry.b} ${entry.p} ${entry.k} ${entry.l ?? ''}`.toLowerCase();
			if (!terms.every((term) => haystack.includes(term))) continue;
			let score = 0;
			const title = entry.t.toLowerCase();
			if (title === q) score += 100;
			if (title.startsWith(q)) score += 50;
			if (title.includes(q)) score += 25;
			if (entry.k === 'page') score += 5;
			scored.push({ result: { entry, href: hrefFor(entry) }, score });
		}
		scored.sort((a, b) => b.score - a.score);
		return scored.slice(0, 60).map((item) => item.result);
	});

	const activeResult = $derived(results[Math.min(activeIndex, results.length - 1)] ?? null);

	$effect(() => {
		if (!open) return;
		const previous = document.body.style.overflow;
		document.body.style.overflow = 'hidden';
		tick().then(() => inputEl?.focus());
		return () => {
			document.body.style.overflow = previous;
		};
	});

	function close() {
		open = false;
		query = '';
		activeIndex = 0;
	}

	function onInputFocus() {
		activeIndex = 0;
		void loadEntries();
	}

	function scrollActive() {
		tick().then(() => {
			const element = resultsEl?.querySelector<HTMLElement>('.search-result.active');
			element?.scrollIntoView({ block: 'nearest' });
		});
	}

	function go(result: Result) {
		close();
		void goto(result.href);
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

	function kindLabel(kind: string): string {
		if (kind === 'package') return 'Package';
		if (kind === 'symbol') return 'Symbol';
		return 'Page';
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
					onfocus={onInputFocus}
					placeholder="Search pages and packages"
					aria-label="Search query"
					autocomplete="off"
					spellcheck="false"
				/>
				<span class="search-close-hint">Esc</span>
			</div>

			{#if loadError}
				<div class="search-empty">The search data could not be loaded</div>
			{:else if !loaded}
				<div class="search-empty">Loading search…</div>
			{:else if results.length}
				<div class="search-results" bind:this={resultsEl}>
					{#each results as result, index (result.href + '|' + result.entry.t)}
						<a
							class="search-result"
							class:active={index === activeIndex}
							href={result.href}
							onclick={close}
							onmouseenter={() => (activeIndex = index)}
						>
							<span class="search-result-top">
								<span class="search-kind">{kindLabel(result.entry.k)}</span>
								<span class="search-result-title">{@html renderInline(result.entry.t)}</span>
								{#if result.entry.k !== 'symbol'}
									<span class="search-result-path">{result.entry.p}</span>
								{/if}
							</span>
							{#if result.entry.b}
								<span class="search-result-brief">{@html renderInline(result.entry.b)}</span>
							{/if}
						</a>
					{/each}
				</div>
			{:else}
				<div class="search-empty">No results for “{query}”.</div>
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
