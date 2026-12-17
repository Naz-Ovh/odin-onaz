<script lang="ts">
	import type { TreeNode } from '$lib/docs';
	import Icon from './Icon.svelte';

	let { nodes }: { nodes: TreeNode[] } = $props();
</script>

{#snippet renderTree(items: TreeNode[])}
	<ul class="file-tree-list">
		{#each items as node}
			<li>
				<div class="file-tree-row" class:is-folder={node.children.length > 0 || node.name.endsWith('/')}>
					<Icon
						name={node.children.length > 0 || node.name.endsWith('/') ? 'folder' : 'file'}
						size={14}
						strokeWidth={1.6}
					/>
					<span>{node.name}</span>
				</div>
				{#if node.children.length > 0}
					<div class="file-tree-children">{@render renderTree(node.children)}</div>
				{/if}
			</li>
		{/each}
	</ul>
{/snippet}

<div class="file-tree">
	{@render renderTree(nodes)}
</div>
