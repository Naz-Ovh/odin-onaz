<script lang="ts">
	import { onMount } from 'svelte';
	import { site } from '$lib/docs';
	import Icon from './Icon.svelte';
	import SearchModal from './SearchModal.svelte';

	let theme = $state<'light' | 'dark'>('light');
	let searchOpen = $state(false);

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

	function onKeydown(event: KeyboardEvent) {
		const target = event.target as HTMLElement | null;
		const typing =
			!!target &&
			(target.tagName === 'INPUT' ||
				target.tagName === 'TEXTAREA' ||
				target.tagName === 'SELECT' ||
				target.isContentEditable);
		if (event.key.toLowerCase() === 'k' && (event.metaKey || event.ctrlKey)) {
			event.preventDefault();
			searchOpen = !searchOpen;
			return;
		}
		if (event.key === '/' && !typing && !searchOpen && !event.metaKey && !event.ctrlKey && !event.altKey) {
			event.preventDefault();
			searchOpen = true;
		}
	}

	onMount(() => {
		theme = document.documentElement.dataset.theme === 'dark' ? 'dark' : 'light';
		window.addEventListener('keydown', onKeydown);
		return () => window.removeEventListener('keydown', onKeydown);
	});
</script>

<header class="site-header">
	<div class="container header-inner">
		<a class="brand" href="/" aria-label="Onaz home">
			<svg class="brand-mark" viewBox="0 0 24 24" aria-hidden="true">
				<rect width="24" height="24" rx="4" fill="var(--accent)" />
				<path
					d="M12 4.8c3.97 0 7.2 3.23 7.2 7.2s-3.23 7.2-7.2 7.2-7.2-3.23-7.2-7.2 3.23-7.2 7.2-7.2Z"
					fill="none"
					stroke="var(--accent-text)"
					stroke-width="2.4"
				/>
				<circle cx="12" cy="12" r="1.7" fill="var(--accent-hover)" />
			</svg>
			<span class="brand-name">Onaz</span>
		</a>

		<nav class="site-nav" aria-label="Primary">
			<a class="nav-link" href="/docs">Docs</a>
			<a class="nav-link" href="/packages">Packages</a>
			<a class="nav-link nav-secondary" href="/docs/reference/benchmarks">Benchmarks</a>
			<a class="nav-link nav-secondary" href="/llms.txt">llms.txt</a>
			<a class="nav-link nav-secondary" href={site.repo_url} target="_blank" rel="noopener noreferrer">
				GitHub
				<Icon name="arrow-up-right" size={12} />
			</a>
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

<SearchModal bind:open={searchOpen} />
