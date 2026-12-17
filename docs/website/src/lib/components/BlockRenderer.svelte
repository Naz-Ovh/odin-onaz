<script lang="ts">
	import type { Block } from '$lib/docs';
	import { normalizeHref } from '$lib/docs';
	import { renderInline } from '$lib/inline';
	import CalloutBlock from './CalloutBlock.svelte';
	import CodeBlock from './CodeBlock.svelte';
	import DoDontBlock from './DoDontBlock.svelte';
	import FileTreeBlock from './FileTreeBlock.svelte';
	import Icon from './Icon.svelte';
	import PackageGroupBlock from './PackageGroupBlock.svelte';
	import TabsBlock from './TabsBlock.svelte';

	let { block }: { block: Block } = $props();
</script>

{#snippet renderBlock(b: Block)}
	{#if b.type === 'heading'}
		<svelte:element this={'h' + b.level} id={b.id}>{b.text}</svelte:element>
	{:else if b.type === 'paragraph'}
		<p>{@html renderInline(b.text)}</p>
	{:else if b.type === 'bullets'}
		<ul class="prose-list">
			{#each b.items as item}
				<li>{@html renderInline(item)}</li>
			{/each}
		</ul>
	{:else if b.type === 'code'}
		<CodeBlock code={b.code} lang={b.lang} title={b.title} />
	{:else if b.type === 'callout'}
		<CalloutBlock block={b} />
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
						{#each b.headers as header}
							<th scope="col">{@html renderInline(header)}</th>
						{/each}
					</tr>
				</thead>
				<tbody>
					{#each b.rows as row}
						<tr>
							{#each row as cell}
								<td>{@html renderInline(cell)}</td>
							{/each}
						</tr>
					{/each}
				</tbody>
			</table>
		</div>
	{:else if b.type === 'file_tree'}
		<FileTreeBlock nodes={b.nodes} />
	{:else if b.type === 'cards'}
		<div class="doc-cards">
			{#each b.items as card}
				<a class="doc-card" href={normalizeHref(card.href)}>
					<span>
						<span class="doc-card-title">{card.title}</span>
						<span class="doc-card-desc">{card.description}</span>
					</span>
					<span class="doc-card-arrow">
						<Icon name="arrow-right" size={15} strokeWidth={1.6} />
					</span>
				</a>
			{/each}
		</div>
	{:else if b.type === 'accordions'}
		<div class="accordions">
			{#each b.items as item}
				<details class="accordion">
					<summary>
						<span>{item.title}</span>
						<span class="accordion-chevron"><Icon name="chevron-right" size={14} /></span>
					</summary>
					<div class="accordion-body blocks-stack">
						{#each item.blocks as child}
							{@render renderBlock(child)}
						{/each}
					</div>
				</details>
			{/each}
		</div>
	{:else if b.type === 'do_dont'}
		<DoDontBlock items={b.items} />
	{:else if b.type === 'package_group'}
		<PackageGroupBlock groupId={b.group_id} />
	{/if}
{/snippet}

{@render renderBlock(block)}
