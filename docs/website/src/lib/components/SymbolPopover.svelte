<script lang="ts">
	import { tick } from 'svelte';
	import type { ReferenceData, SearchShort, SymbolEntry } from '#lib/data.ts';

	let { part }: { part: string } = $props();

	type PopoverEl = HTMLElement & { showPopover: () => void; hidePopover: () => void };

	let popEl: PopoverEl | undefined = $state();
	let symbol = $state<SymbolEntry | null>(null);
	let symbolName = $state('');
	let shownKey = $state('');
	let loading = $state(false);
	let currentTarget: HTMLElement | null = null;

	const symbolCache = new Map<string, SymbolEntry | null>();
	const searchCache = new Map<string, Promise<SearchShort[] | null>>();

	async function fetchJson<T>(url: string): Promise<T | null> {
		try {
			const res = await fetch(url);
			if (!res.ok) return null;
			return (await res.json()) as T;
		} catch {
			return null;
		}
	}

	function loadSearch(lib: string): Promise<SearchShort[] | null> {
		const hit = searchCache.get(lib);
		if (hit) return hit;
		const promise = (async () => {
			const data = await fetchJson<SearchShort[]>(`/data/${lib}/search.json`);
			if (!data) {
				searchCache.delete(lib);
				return null;
			}
			return data;
		})();
		searchCache.set(lib, promise);
		return promise;
	}

	async function loadSymbol(lib: string, key: string): Promise<SymbolEntry | null> {
		const cacheKey = `${lib}:${key}`;
		if (symbolCache.has(cacheKey)) return symbolCache.get(cacheKey) ?? null;
		const name = key.slice(key.lastIndexOf('.') + 1);
		let failed = false;
		let found: SymbolEntry | null = null;
		const entries = await loadSearch(lib);
		if (!entries) failed = true;
		const files: string[] = [];
		const hit = entries?.find((entry) => entry.k === 'symbol' && entry.t === key);
		if (hit) {
			const rel = hit.p.replace(`/${lib}/docs/reference/`, '').replace(/\//g, '-');
			files.push(`/data/${lib}/reference/${rel}.json`);
		}
		files.push(`/data/${lib}/reference/${lib}.json`);
		for (const file of files) {
			const ref = await fetchJson<ReferenceData>(file);
			if (!ref) {
				failed = true;
				continue;
			}
			for (const group of ref.groups) {
				const sym = group.symbols.find((item) => item.name === name);
				if (sym) {
					found = sym;
					break;
				}
			}
			if (found) break;
		}
		if (found || !failed) symbolCache.set(cacheKey, found);
		return found;
	}

	function place(target: HTMLElement) {
		if (!popEl) return;
		const rect = target.getBoundingClientRect();
		const width = Math.min(380, window.innerWidth - 16);
		const left = Math.max(8, Math.min(rect.left, window.innerWidth - width - 8));
		const height = popEl.offsetHeight;
		let top = rect.bottom + 8;
		if (height > 0 && top + height > window.innerHeight - 8) {
			top = rect.top - height - 8;
		}
		popEl.style.left = `${left}px`;
		popEl.style.top = `${Math.max(8, top)}px`;
		popEl.style.width = `${width}px`;
	}

	async function show(target: HTMLElement) {
		const lib = target.dataset.symLib ?? '';
		const key = target.dataset.sym ?? '';
		if (!lib || !key || lib !== part) return;
		currentTarget = target;
		symbolName = key;
		if (symbol && shownKey === key && !loading) {
			try {
				popEl?.showPopover();
			} catch {
				// Already open.
			}
			await tick();
			if (currentTarget === target) place(target);
			return;
		}
		symbol = null;
		loading = true;
		try {
			popEl?.showPopover();
		} catch {
			// Already open.
		}
		await tick();
		if (currentTarget === target) place(target);
		const found = await loadSymbol(lib, key);
		if (currentTarget !== target) return;
		symbol = found;
		shownKey = key;
		loading = false;
		await tick();
		if (currentTarget === target) place(target);
	}

	function hide() {
		currentTarget = null;
		try {
			popEl?.hidePopover();
		} catch {
			// Already closed.
		}
	}

	function targetFrom(event: Event): HTMLElement | null {
		const target = event.target;
		return target instanceof HTMLElement ? target.closest<HTMLElement>('[data-sym]') : null;
	}

	function onPointer(event: PointerEvent) {
		if (event.pointerType === 'touch') return;
		const target = targetFrom(event);
		if (target && target !== currentTarget) void show(target);
	}

	function onLeave(event: PointerEvent) {
		const target = targetFrom(event);
		if (target && target === currentTarget) {
			const related = event.relatedTarget;
			if (!(related instanceof Node && popEl?.contains(related))) hide();
		}
	}

	function onFocus(event: FocusEvent) {
		const target = targetFrom(event);
		if (target && target !== currentTarget) void show(target);
	}

	function onBlur(event: FocusEvent) {
		const target = targetFrom(event);
		if (target === currentTarget) {
			const related = event.relatedTarget;
			if (!(related instanceof Node && popEl?.contains(related))) hide();
		}
	}

	function onKeydown(event: KeyboardEvent) {
		if (event.key === 'Escape') hide();
	}
</script>

<svelte:window
	onpointerover={onPointer}
	onpointerout={onLeave}
	onfocusin={onFocus}
	onfocusout={onBlur}
	onkeydown={onKeydown}
/>

{#if part !== 'docs' && part}
	<div id="sym-popover" class="sym-popover" popover="manual" bind:this={popEl} role="note" aria-label={symbolName}>
		{#if loading}
			<p class="sym-pop-loading">Loading {symbolName}…</p>
		{:else if symbol}
			<p class="sym-pop-name">{symbolName}</p>
			<pre class="sym-pop-sig">{symbol.signature}</pre>
			{#if symbol.does}<p>{symbol.does}</p>{/if}
			{#if symbol.fails}<p><strong>Fails:</strong> {symbol.fails}</p>{/if}
			{#if symbol.memory}<p><strong>Memory:</strong> {symbol.memory}</p>{/if}
			{#if symbol.thread}<p><strong>Thread:</strong> {symbol.thread}</p>{/if}
			{#if symbol.use}<p><strong>Use:</strong> {symbol.use}</p>{/if}
			{#if symbol.see}<p><strong>See:</strong> {symbol.see}</p>{/if}
		{:else}
			<p class="sym-pop-loading">No entry for {symbolName}.</p>
		{/if}
	</div>
{/if}
