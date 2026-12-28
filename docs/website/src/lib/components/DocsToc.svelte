<script lang="ts">
	import type { TocEntry } from '#lib/data.ts';
	import { inlinePlain } from '#lib/inline.ts';

	let { toc }: { toc: TocEntry[] } = $props();
	let activeId = $state('');

	$effect(() => {
		if (!toc.length) return;
		activeId = toc[0].id;
		const headings = toc
			.map((entry) => document.getElementById(entry.id))
			.filter((element): element is HTMLElement => Boolean(element));
		if (!headings.length) return;
		const observer = new IntersectionObserver(
			(entries) => {
				const visible = entries
					.filter((entry) => entry.isIntersecting)
					.sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top);
				if (visible[0]) activeId = visible[0].target.id;
			},
			{ rootMargin: '-80px 0px -70% 0px', threshold: [0, 1] }
		);
		for (const heading of headings) observer.observe(heading);
		return () => observer.disconnect();
	});
</script>

{#if toc.length}
	<div class="docs-toc">
		<p class="docs-toc-title">On this page</p>
		<ul class="docs-toc-list">
			{#each toc as entry (entry.id)}
				<li>
					<a
						class="toc-link level-{entry.level}"
						class:active={activeId === entry.id}
						href="#{entry.id}"
						onclick={() => (activeId = entry.id)}
					>
						{inlinePlain(entry.text)}
					</a>
				</li>
			{/each}
		</ul>
	</div>
{/if}
