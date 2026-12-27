<script lang="ts">
	import type { Block } from '$lib/data';
	import CodeBlock from './CodeBlock.svelte';
	import FileTreeBlock from './FileTreeBlock.svelte';
	import TabsBlock from './TabsBlock.svelte';

	let { block }: { block: Block } = $props();
</script>

{#snippet renderBlock(b: Block)}
	{#if b.type === 'heading'}
		<svelte:element this={'h' + b.level} id={b.id}>{@html b.html ?? b.text}</svelte:element>
	{:else if b.type === 'paragraph'}
		<p>{@html b.html ?? b.text}</p>
	{:else if b.type === 'bullets'}
		<ul class="prose-list">
			{#each b.items as item, index}
				<li>{@html b.itemsHtml?.[index] ?? item}</li>
			{/each}
		</ul>
	{:else if b.type === 'code'}
		<CodeBlock code={b.code} lang={b.lang} title={b.title} titleHtml={b.titleHtml} html={b.html} />
	{:else if b.type === 'callout'}
		<div class="callout callout-{b.kind}">
			<div class="callout-content">
				{#if b.title}<p class="callout-title">{b.title}</p>{/if}
				<p class="callout-body">{@html b.bodyHtml ?? b.body}</p>
			</div>
		</div>
	{:else if b.type === 'tabs'}
		<TabsBlock block={b} {renderBlock} />
	{:else if b.type === 'steps'}
		<ol class="steps">
			{#each b.items as item, index}
				<li class="step">
					<div class="step-head">
						<span class="step-num">{index + 1}</span>
						<span class="step-title">{item.title}</span>
					</div>
					<div class="step-body blocks-stack">
						{#each item.blocks as child}
							{@render renderBlock(child)}
						{/each}
					</div>
				</li>
			{/each}
		</ol>
	{:else if b.type === 'table'}
		<div class="table-wrap">
			<table>
				<thead>
					<tr>
						{#each b.headers as header, index}
							<th scope="col">{@html b.headersHtml?.[index] ?? header}</th>
						{/each}
					</tr>
				</thead>
				<tbody>
					{#each b.rows as row, rowIndex}
						<tr>
							{#each row as cell, cellIndex}
								<td>{@html b.rowsHtml?.[rowIndex]?.[cellIndex] ?? cell}</td>
							{/each}
						</tr>
					{/each}
				</tbody>
			</table>
		</div>
	{:else if b.type === 'file_tree'}
		<FileTreeBlock nodes={b.nodes} />
	{:else if b.type === 'cards'}
		<ul class="link-list">
			{#each b.items as card}
				{#if card.href}
					<li>
						<a href={card.href}>{card.title}</a>
						{#if card.description}<span> — {card.description}</span>{/if}
					</li>
				{:else}
					<li>
						<strong>{card.title}</strong>
						{#if card.description}<span> — {card.description}</span>{/if}
					</li>
				{/if}
			{/each}
		</ul>
	{:else if b.type === 'accordions'}
		<div class="accordions">
			{#each b.items as item}
				<details class="accordion">
					<summary>{item.title}</summary>
					<div class="accordion-body blocks-stack">
						{#each item.blocks as child}
							{@render renderBlock(child)}
						{/each}
					</div>
				</details>
			{/each}
		</div>
	{:else if b.type === 'do_dont'}
		<div class="dodont-list">
			{#each b.items as item}
				<div class="dodont-item">
					{#if item.title}<h3 class="dodont-title" id={item.titleId}>{@html item.titleHtml ?? item.title}</h3>{/if}
					<div class="dodont-grid">
						<div class="dodont-panel dont">
							<p class="dodont-panel-head">WRONG</p>
							<CodeBlock code={item.dont_code} lang={item.lang} chrome={false} html={item.dontHtml} />
						</div>
						<div class="dodont-panel do">
							<p class="dodont-panel-head">RIGHT</p>
							<CodeBlock code={item.do_code} lang={item.lang} chrome={false} html={item.doHtml} />
						</div>
					</div>
					{#if item.note}
						<p class="dodont-note">Why: {@html item.noteHtml ?? item.note}</p>
					{/if}
				</div>
			{/each}
		</div>
	{:else if b.type === 'package_group'}
		<ul class="pkg-list">
			{#each b.packages ?? [] as pkg}
				<li>
					<a href={pkg.path}><code>{pkg.title}</code></a>
					{#if pkg.brief}<span> — {pkg.brief}</span>{/if}
				</li>
			{/each}
		</ul>
	{/if}
{/snippet}

{@render renderBlock(block)}
