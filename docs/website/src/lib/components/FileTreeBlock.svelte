<script lang="ts">
	import type { TreeNode } from '#lib/data.ts';

	let { nodes }: { nodes: TreeNode[] } = $props();
</script>

{#snippet renderTree(items: TreeNode[])}
	<ul class="file-tree-list">
		{#each items as node}
			<li>
				<span>{node.name}</span>
				{#if node.children.length > 0}
					{@render renderTree(node.children)}
				{/if}
			</li>
		{/each}
	</ul>
{/snippet}

<div class="file-tree">
	{@render renderTree(nodes)}
</div>
