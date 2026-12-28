<script lang="ts">
	import { escapeHtml, inlinePlain, renderInline } from '#lib/inline.ts';
	import type { MenuData, ReferenceData, SymbolEntry } from '#lib/data.ts';
	import CodeBlock from './CodeBlock.svelte';
	import CopyButton from './CopyButton.svelte';
	import DocsLayout from './DocsLayout.svelte';
	import PageActions from './PageActions.svelte';
	import { referenceToMarkdown } from '#lib/markdown.ts';

	let {
		reference,
		part,
		menu,
		currentPath,
		repoUrl
	}: {
		reference: ReferenceData;
		part: string;
		menu: MenuData;
		currentPath: string;
		repoUrl: string;
	} = $props();

	let query = $state('');
	let expanded = $state<Record<string, boolean>>({});

	const toc = $derived(
		reference.groups.map((group) => ({
			level: 2,
			id: `group-${group.id}`,
			text: group.title
		}))
	);

	function symbolVisible(sym: SymbolEntry): boolean {
		const q = query.trim().toLowerCase();
		if (!q) return true;
		return sym.name.toLowerCase().includes(q);
	}

	function groupSymbols(group: ReferenceData['groups'][number]): SymbolEntry[] {
		return group.symbols.filter(symbolVisible);
	}

	function sigLineCount(sym: SymbolEntry): number {
		return sym.signature.split('\n').length;
	}

	function isLong(sym: SymbolEntry): boolean {
		return sigLineCount(sym) > 14;
	}

	function repoFileLink(sym: SymbolEntry): string {
		return `${repoUrl.replace(/\/$/, '')}/blob/main/${sym.alias_file ?? sym.file}#L${sym.alias_line ?? sym.line}`;
	}

	const copyText = $derived(referenceToMarkdown(reference));
	const editHref = $derived(`${repoUrl.replace(/\/$/, '')}/blob/main/${reference.path}`);
</script>

<svelte:head>
	<title>{inlinePlain(reference.title)} reference · Onaz Docs</title>
	<meta name="description" content={inlinePlain(reference.brief)} />
</svelte:head>

<DocsLayout {part} {menu} {currentPath} toc={toc} editHref={editHref} copyText={copyText}>
	<article class="reference-page">
		<header class="doc-header">
			<h1>{reference.title}</h1>
			{#if reference.brief}
				<p class="doc-brief">{@html reference.briefHtml ?? reference.brief}</p>
			{/if}
			<div class="import-line">
				<code>import "{reference.import}"</code>
				<CopyButton text={`import "${reference.import}"`} label="Copy import line" />
			</div>
		</header>

		<PageActions copyText={copyText} {editHref} class="docs-mobile-actions" />

		<div class="ref-filter">
			<label for="ref-filter-input">Filter symbols</label>
			<input
				id="ref-filter-input"
				type="search"
				placeholder="Filter by name"
				bind:value={query}
				autocomplete="off"
				spellcheck="false"
			/>
		</div>

		{#each reference.groups as group (group.id)}
			{@const visible = groupSymbols(group)}
			{#if visible.length}
				<details class="symbol-group" id={`group-${group.id}`} open={group.id !== 'internal'}>
					<summary>
						<span>{group.title}</span>
						<span class="symbol-group-count">{visible.length}</span>
					</summary>

					{#each visible as sym (sym.name)}
						<article class="symbol-entry" id={escapeHtml(sym.name)}>
							<div class="symbol-head">
								<h2><a href="#{sym.name}">{sym.name}</a></h2>
								<a
									class="symbol-file"
									href={repoFileLink(sym)}
									target="_blank"
									rel="noopener noreferrer"
								>
									{sym.alias_file ?? sym.file}:{sym.alias_line ?? sym.line}
								</a>
							</div>

							{#if isLong(sym) && !expanded[sym.name]}
								<pre class="symbol-sig"><code>{@html sym.sigHtml ?? escapeHtml(sym.signature)}</code></pre>
								<button
									type="button"
									class="btn-text symbol-more"
									onclick={() => (expanded[sym.name] = true)}
								>
									Show all {sigLineCount(sym)} lines
								</button>
							{:else}
								<pre class="symbol-sig"><code>{@html (expanded[sym.name] ? sym.sigHtmlFull : sym.sigHtml) ?? escapeHtml(sym.signature)}</code></pre>
								{#if isLong(sym)}
									<button
										type="button"
										class="btn-text symbol-more"
										onclick={() => (expanded[sym.name] = false)}
									>
										Show fewer lines
									</button>
								{/if}
							{/if}

							{#if sym.member_signatures?.length}
								<ul class="symbol-members">
									{#each sym.member_signatures as sig (sig)}
										<li><code>{sig}</code></li>
									{/each}
								</ul>
							{/if}

							{#if sym.does}
								<p class="symbol-text">{@html renderInline(sym.does)}</p>
							{/if}

							<dl class="symbol-fields">
								{#if sym.fails}
									<div><dt>Fails</dt><dd>{@html renderInline(sym.fails)}</dd></div>
								{/if}
								{#if sym.memory}
									<div><dt>Memory</dt><dd>{@html renderInline(sym.memory)}</dd></div>
								{/if}
								{#if sym.thread}
									<div><dt>Thread</dt><dd>{@html renderInline(sym.thread)}</dd></div>
								{/if}
								{#if sym.use}
									<div><dt>Use</dt><dd><code>{sym.use}</code></dd></div>
								{/if}
								{#if sym.seeLinks?.length}
									<div>
										<dt>See</dt>
										<dd>
											{#each sym.seeLinks as link, linkIndex (link.href + '|' + link.label)}{#if linkIndex > 0}{', '}{/if}<a
													href={link.href}>{link.label}</a
												>{/each}
										</dd>
									</div>
								{:else if sym.see}
									<div><dt>See</dt><dd>{@html renderInline(sym.see)}</dd></div>
								{/if}
								{#if sym.alias_of}
									<div><dt>Alias</dt><dd><code>{sym.alias_of}</code></dd></div>
								{/if}
								{#if sym.platform}
									<div><dt>Platform</dt><dd>{sym.platform}</dd></div>
								{/if}
							</dl>

							{#if sym.fields?.length}
								<ul class="symbol-members">
									{#each sym.fields as field (field.name)}
										<li>
											<code>{field.name}: {field.type}</code>
											{#if field.comment}<span> — {@html renderInline(field.comment)}</span>{/if}
										</li>
									{/each}
								</ul>
							{/if}

							{#if sym.enum_values?.length}
								<ul class="symbol-members">
									{#each sym.enum_values as value (value.name)}
										<li>
											<code>{value.name}</code>
											{#if value.comment}<span> — {@html renderInline(value.comment)}</span>{/if}
										</li>
									{/each}
								</ul>
							{/if}

							{#if sym.trap}
								<div class="dodont-item symbol-trap">
									<div class="dodont-grid">
										<div class="dodont-panel dont">
											<p class="dodont-panel-head">WRONG</p>
											<CodeBlock code={sym.trap.wrong} chrome={false} />
										</div>
										<div class="dodont-panel do">
											<p class="dodont-panel-head">RIGHT</p>
											<CodeBlock code={sym.trap.right} chrome={false} />
										</div>
									</div>
									<p class="dodont-note">Why: {@html renderInline(sym.trap.why)}</p>
								</div>
							{/if}
						</article>
					{/each}
				</details>
			{/if}
		{/each}

		{#if query.trim() && reference.groups.every((group) => groupSymbols(group).length === 0)}
			<p class="empty-note">No symbol matches “{query}”.</p>
		{/if}
	</article>
</DocsLayout>
