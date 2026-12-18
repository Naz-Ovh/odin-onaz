<script lang="ts">
	import type { Page } from '$lib/docs';
	import { getPageAncestors, getPageByKey, getPrevNextPages, pageHref } from '$lib/docs';
	import BlockRenderer from './BlockRenderer.svelte';
	import CopyButton from './CopyButton.svelte';
	import DocsSidebar from './DocsSidebar.svelte';
	import DocsToc from './DocsToc.svelte';
	import Icon from './Icon.svelte';

	let { page }: { page: Page } = $props();
	let sidebarOpen = $state(false);

	const prevNext = $derived(getPrevNextPages(page));
	const ancestors = $derived([...getPageAncestors(page)].reverse());
	const childPages = $derived(page.children ?? []);
	const seePages = $derived(
		page.see
			.map((key) => getPageByKey(key))
			.filter((related): related is Page => Boolean(related))
	);
	const cliCommand = $derived('onaz docs details ' + page.key);
</script>

<svelte:head>
	<title>{page.title} · Onaz Docs</title>
	<meta name="description" content={page.brief} />
</svelte:head>

<div class="docs-shell">
	<div class="docs-grid">
		<aside class="docs-sidebar-col" aria-label="Documentation navigation">
			<DocsSidebar activeKey={page.key} />
		</aside>

		<div class="docs-main">
			<button
				type="button"
				class="docs-mobile-toggle"
				aria-expanded={sidebarOpen}
				aria-controls="docs-mobile-drawer"
				onclick={() => (sidebarOpen = true)}
			>
				<Icon name="menu" size={15} /> Contents
			</button>

			<article>
				<header class="doc-header">
					{#if page.parent && ancestors.length}
						<nav class="doc-breadcrumb" aria-label="Breadcrumb">
							<ol>
								{#each ancestors as ancestor (ancestor.key)}
									<li>
										<a href={pageHref(ancestor)}>{ancestor.title}</a>
										<span class="doc-breadcrumb-sep" aria-hidden="true">/</span>
									</li>
								{/each}
								<li>
									<span class="doc-breadcrumb-current" aria-current="page">{page.title}</span>
								</li>
							</ol>
						</nav>
					{/if}
					<h1 class="doc-title">{page.title}</h1>
					<p class="doc-brief">{page.brief}</p>
				</header>

				<div class="doc-body prose">
					{#each page.blocks as block}
						<BlockRenderer {block} />
					{/each}
				</div>

				{#if childPages.length}
					<section class="doc-children" aria-labelledby="doc-children-title">
						<h2 class="doc-children-title" id="doc-children-title">In this section</h2>
						<div class="doc-cards">
							{#each childPages as child (child.key)}
								<a class="doc-card" href={pageHref(child)}>
									<span>
										<span class="doc-card-title">{child.title}</span>
										<span class="doc-card-desc">{child.brief}</span>
									</span>
									<span class="doc-card-arrow">
										<Icon name="arrow-right" size={15} strokeWidth={1.6} />
									</span>
								</a>
							{/each}
						</div>
					</section>
				{/if}

				<div class="doc-cli">
					<span class="doc-cli-label">CLI</span>
					<code>{cliCommand}</code>
					<CopyButton text={cliCommand} label="Copy CLI command" />
				</div>

				{#if seePages.length}
					<section class="doc-see" aria-labelledby="see-also-title">
						<h2 class="doc-see-title" id="see-also-title">See also</h2>
						<div class="see-links">
							{#each seePages as related}
								<a class="see-link" href={pageHref(related)}>
									{related.title}
									<Icon name="arrow-right" size={13} />
								</a>
							{/each}
						</div>
					</section>
				{/if}

				<nav class="doc-pager" aria-label="Page navigation">
					{#if prevNext.prev}
						<a class="pager-link" href={pageHref(prevNext.prev)}>
							<span class="pager-dir"><Icon name="arrow-left" size={13} /> Previous</span>
							<span class="pager-title">{prevNext.prev.title}</span>
						</a>
					{:else}
						<span class="pager-spacer" aria-hidden="true"></span>
					{/if}
					{#if prevNext.next}
						<a class="pager-link next" href={pageHref(prevNext.next)}>
							<span class="pager-dir">Next <Icon name="arrow-right" size={13} /></span>
							<span class="pager-title">{prevNext.next.title}</span>
						</a>
					{:else}
						<span class="pager-spacer" aria-hidden="true"></span>
					{/if}
				</nav>
			</article>
		</div>

		<aside class="docs-toc-col" aria-label="On this page">
			<DocsToc toc={page.toc} />
		</aside>
	</div>
</div>

{#if sidebarOpen}
	<button
		type="button"
		class="docs-drawer-overlay"
		aria-label="Close navigation"
		onclick={() => (sidebarOpen = false)}
	></button>
	<aside class="docs-drawer-panel" id="docs-mobile-drawer" aria-label="Documentation navigation">
		<div class="docs-drawer-head">
			<span>Documentation</span>
			<button type="button" class="icon-btn" aria-label="Close navigation" onclick={() => (sidebarOpen = false)}>
				<Icon name="close" size={16} />
			</button>
		</div>
		<DocsSidebar activeKey={page.key} onnavigate={() => (sidebarOpen = false)} />
	</aside>
{/if}
