<script lang="ts">
	import { onMount } from 'svelte';
	import { page } from '$app/state';
	import type { LibraryInfo } from '#lib/data.ts';
	import Icon from './Icon.svelte';
	import SearchModal from './SearchModal.svelte';

	let {
		libraries,
		part,
		currentName,
		docsHref,
		referenceHref,
		examplesHref
	}: {
		libraries: LibraryInfo[];
		part: string;
		currentName: string;
		docsHref: string;
		referenceHref: string;
		examplesHref: string;
	} = $props();

	let theme = $state<'light' | 'dark'>('light');
	let searchOpen = $state(false);
	let switcherEl: HTMLDetailsElement | undefined = $state();

	function applyTheme(next: 'light' | 'dark') {
		document.documentElement.dataset.theme = next;
		try {
			localStorage.setItem('onaz-theme', next);
		} catch {
			// Storage can be unavailable in private contexts.
		}
	}

	function toggleTheme() {
		theme = theme === 'dark' ? 'light' : 'dark';
		applyTheme(theme);
	}

	function closeSwitcher() {
		if (switcherEl) switcherEl.open = false;
	}

	function onSwitcherKeydown(event: KeyboardEvent) {
		if (event.key === 'Escape') {
			closeSwitcher();
			switcherEl?.querySelector<HTMLElement>('summary')?.focus();
		}
	}

	$effect(() => {
		if (!switcherEl) return;
		switcherEl.addEventListener('keydown', onSwitcherKeydown);
		return () => switcherEl?.removeEventListener('keydown', onSwitcherKeydown);
	});

	function onWindowClick(event: MouseEvent) {
		if (!switcherEl?.open) return;
		const target = event.target;
		if (target instanceof Node && !switcherEl.contains(target)) closeSwitcher();
	}

	function onKeydown(event: KeyboardEvent) {
		if (event.key.toLowerCase() === 'k' && (event.metaKey || event.ctrlKey)) {
			event.preventDefault();
			searchOpen = !searchOpen;
		}
	}

	onMount(() => {
		theme = document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light';
		window.addEventListener('keydown', onKeydown);
		window.addEventListener('click', onWindowClick);
		return () => {
			window.removeEventListener('keydown', onKeydown);
			window.removeEventListener('click', onWindowClick);
		};
	});

	const pathname = $derived(page.url.pathname);
	const docsActive = $derived(pathname === docsHref || pathname.startsWith(docsHref + '/'));
	const referenceActive = $derived(pathname === referenceHref || pathname.startsWith(referenceHref + '/'));
	const examplesActive = $derived(pathname === examplesHref);
	const brandHref = $derived(part && part !== 'docs' ? `/${part}` : '/');
</script>

<header class="site-header">
	<div class="header-inner">
		<div class="brand-area">
			<a class="brand" href={brandHref} aria-label={`${currentName} home`}>
				<svg class="brand-mark" viewBox="0 0 24 24" aria-hidden="true">
					<path d="M12 3.5 20.5 12 12 20.5 3.5 12Z" fill="none" stroke="currentColor" stroke-width="2" />
					<circle cx="12" cy="12" r="2" fill="currentColor" />
				</svg>
				<span class="brand-name">{currentName}</span>
			</a>

			<details class="lib-switcher" bind:this={switcherEl}>
				<summary class="switcher-summary" aria-label="Switch library">
					<span class="sr-only">Switch library</span>
					<Icon name="chevron-down" size={15} />
				</summary>
				<div class="switcher-menu">
					<a href="/" onclick={closeSwitcher}>Onaz</a>
					{#each libraries as lib (lib.id)}
						<a href={lib.home} onclick={closeSwitcher}>
							<span class="switcher-dot dot-{lib.id}" aria-hidden="true"></span>
							{lib.name}
						</a>
					{/each}
					<a href="/docs" onclick={closeSwitcher}>General docs</a>
					<a href="/packages" onclick={closeSwitcher}>Packages</a>
				</div>
			</details>
		</div>

		<nav class="site-nav" aria-label="Primary">
			<a class="nav-link" href={docsHref} aria-current={docsActive && !referenceActive ? 'page' : undefined}>Docs</a>
			<a class="nav-link nav-ref" href={referenceHref} aria-current={referenceActive ? 'page' : undefined}>Reference</a>
			<a
				class="nav-link nav-examples"
				href={examplesHref}
				aria-current={examplesActive && !docsActive ? 'page' : undefined}>Examples</a
			>
		</nav>

		<div class="header-actions">
			<button
				type="button"
				class="search-trigger"
				aria-label="Search docs and packages"
				aria-haspopup="dialog"
				aria-expanded={searchOpen}
				onclick={() => (searchOpen = true)}
			>
				<Icon name="search" size={15} />
				<span class="search-trigger-label">Search</span>
				<kbd>Ctrl K</kbd>
			</button>
			<button
				type="button"
				class="icon-btn"
				aria-label={theme === 'dark' ? 'Switch to light theme' : 'Switch to dark theme'}
				title={theme === 'dark' ? 'Light theme' : 'Dark theme'}
				onclick={toggleTheme}
			>
				<Icon name={theme === 'dark' ? 'sun' : 'moon'} size={16} />
			</button>
		</div>
	</div>
</header>

<SearchModal bind:open={searchOpen} {part} />
