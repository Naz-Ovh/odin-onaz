<script lang="ts">
	import {
		getGuidePage,
		getPackageByImport,
		getPackageBySlug,
		getPackageGroup,
		pageHref,
		pkgRel,
		pkgUrl
	} from '$lib/docs';
	import type { Page } from '$lib/docs';
	import { renderInline } from '$lib/inline';
	import CodeBlock from '$lib/components/CodeBlock.svelte';
	import CopyButton from '$lib/components/CopyButton.svelte';
	import Icon from '$lib/components/Icon.svelte';

	let { data }: { data: { slug: string } } = $props();

	const pkg = $derived(getPackageBySlug(data.slug));
	const group = $derived(pkg ? getPackageGroup(pkg) : undefined);
	const guide = $derived(pkg ? getGuidePage(pkg.guide) : undefined);
	const related = $derived(
		group && pkg ? group.packages.filter((item) => pkgRel(item) !== pkgRel(pkg)) : []
	);
	const deps = $derived(
		pkg
			? pkg.depends.map((dep) => ({ dep, target: getPackageByImport(dep) }))
			: []
	);
	const pkgParagraphs = $derived(pkg ? splitParagraphs(pkg.details) : []);

	function platformLabel(value: string): string {
		switch (value) {
			case 'linux':
				return 'Linux';
			case 'windows':
				return 'Windows';
			case 'darwin':
				return 'macOS';
			case 'wasm':
				return 'WASM';
			default:
				return value;
		}
	}

	function splitParagraphs(text: string | undefined): string[] {
		return (text ?? '')
			.split(/\n\s*\n+/)
			.map((part) => part.trim())
			.filter(Boolean);
	}
</script>

<svelte:head>
	<title>{pkg ? pkg.name + ' · Onaz Packages' : 'Package not found · Onaz'}</title>
	<meta name="description" content={pkg?.brief ?? 'Onaz package reference.'} />
</svelte:head>

<div class="container">
	{#if pkg}
		<article class="pkg-detail">
			<header class="pkg-head">
				<h1 class="pkg-title">{pkg.name}</h1>
				<p class="pkg-lead">{pkg.brief}</p>
			</header>

			<div class="pkg-meta">
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">Import path</div>
					<div class="pkg-meta-value">
						<code>{pkg.import_path}</code>
						<CopyButton text={'import "' + pkg.import_path + '"'} label="Copy import statement" />
					</div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">Source path</div>
					<div class="pkg-meta-value"><code>{pkg.path}</code></div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">Status</div>
					<div class="pkg-meta-value"><span class="badge">{pkg.status}</span></div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">Area</div>
					<div class="pkg-meta-value">
						{#if group}
							<a class="meta-link" href={'/packages?group=' + group.id}>{group.title}</a>
						{:else}
							<span>None</span>
						{/if}
					</div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">Platforms</div>
					<div class="pkg-meta-value">
						{#each pkg.platforms as platformName}
							<span class="badge badge-mono">{platformLabel(platformName)}</span>
						{/each}
					</div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">WASM</div>
					<div class="pkg-meta-value">
						{#if pkg.wasm_safe}
							<span class="badge badge-accent">WASM-safe</span>
						{:else}
							<span class="badge">Native only</span>
						{/if}
					</div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">Dependencies</div>
					<div class="pkg-meta-value">
						{#if deps.length}
							{#each deps as item}
								{#if item.target}
									<a class="meta-link" href={pkgUrl(item.target)}><code>{item.dep}</code></a>
								{:else}
									<code>{item.dep}</code>
								{/if}
							{/each}
						{:else}
							<span>None</span>
						{/if}
					</div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">Linked guide</div>
					<div class="pkg-meta-value">
						{#if guide}
							<a class="meta-link" href={pageHref(guide)}>{guide.title}</a>
						{:else}
							<span>None</span>
						{/if}
					</div>
				</div>
				<div class="pkg-meta-item">
					<div class="pkg-meta-label">CLI lookup</div>
					<div class="pkg-meta-value">
						<code>onaz docs pkg {pkg.import_path}</code>
						<CopyButton text={'onaz docs pkg ' + pkg.import_path} label="Copy CLI command" />
					</div>
				</div>
			</div>

			{#if pkgParagraphs.length}
				<div class="pkg-details">
					{#each pkgParagraphs as paragraph}
						<p>{@html renderInline(paragraph)}</p>
					{/each}
				</div>
			{/if}

			{#if pkg.highlights.length}
				<section class="pkg-section">
					<h2>Highlights</h2>
					<ul class="pkg-highlights">
						{#each pkg.highlights as highlight}
							<li><Icon name="check" size={15} /> <span>{highlight}</span></li>
						{/each}
					</ul>
				</section>
			{/if}

			{#if pkg.api.length}
				<section class="pkg-section">
					<h2>API signatures</h2>
					<div class="api-list">
						{#each pkg.api as entry}
							{@const detailParagraphs = splitParagraphs(entry.details)}
							{@const exampleCode = (entry.example ?? '').trim() ? entry.example : ''}
							<article class="api-item" class:rich={detailParagraphs.length > 0 || exampleCode !== ''}>
								<div class="api-item-head">
									<code class="api-name">{entry.name}</code>
									<code class="api-sig">{entry.sig}</code>
								</div>
								<p class="api-brief">{entry.brief}</p>
								{#if detailParagraphs.length}
									<div class="api-details">
										{#each detailParagraphs as paragraph}
											<p>{@html renderInline(paragraph)}</p>
										{/each}
									</div>
								{/if}
								{#if exampleCode}
									<div class="api-example">
										<CodeBlock lang="odin" title={entry.name} code={entry.example} />
									</div>
								{/if}
							</article>
						{/each}
					</div>
				</section>
			{/if}

			{#if pkg.example}
				<section class="pkg-section">
					<h2>Example</h2>
					<CodeBlock code={pkg.example} lang="odin" title="example.odin" />
				</section>
			{/if}

			<div class="doc-cli">
				<span class="doc-cli-label">CLI</span>
				<code>{'onaz docs pkg ' + pkg.import_path}</code>
				<CopyButton text={'onaz docs pkg ' + pkg.import_path} label="Copy CLI command" />
			</div>

			{#if related.length}
				<section class="pkg-section">
					<h2>More in {group ? group.title : 'this area'}</h2>
					<div class="pkg-related">
						{#each related as sibling}
							<a href={pkgUrl(sibling)}>{pkgRel(sibling)}</a>
						{/each}
					</div>
				</section>
			{/if}

			<section class="pkg-section">
				<a class="btn btn-secondary btn-sm" href="/packages">
					<Icon name="arrow-left" size={13} /> Browse all packages
				</a>
			</section>
		</article>
	{:else}
		<div class="packages-page">
			<h1 class="page-title">Package not found</h1>
			<p class="page-lead">That package does not exist in the Onaz catalog.</p>
			<p class="pkg-section"><a class="btn btn-secondary" href="/packages">Back to packages</a></p>
		</div>
	{/if}
</div>
