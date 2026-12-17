<script lang="ts">
	import { getPackageGroupById, pkgRel, pkgUrl } from '$lib/docs';
	import Icon from './Icon.svelte';

	let { groupId }: { groupId: string } = $props();
	const group = $derived(getPackageGroupById(groupId));
</script>

{#if group}
	<div class="pkg-group">
		<div class="pkg-group-head">
			<div>
				<h3 class="pkg-group-title">{group.title}</h3>
				<p class="pkg-group-desc">{group.description}</p>
			</div>
			<a class="pkg-group-link" href="/packages?group={group.id}">
				View in catalog <Icon name="arrow-right" size={13} />
			</a>
		</div>
		<div class="pkg-group-grid">
			{#each group.packages as pkg}
				<a class="pkg-group-card" href={pkgUrl(pkg)}>
					<span class="pkg-group-card-title">{pkgRel(pkg)}</span>
					<span class="pkg-group-card-brief">{pkg.brief}</span>
					<span class="pkg-group-card-meta">
						{#if pkg.wasm_safe}
							<span class="badge badge-accent">WASM-safe</span>
						{/if}
						<span class="badge">{pkg.status}</span>
					</span>
				</a>
			{/each}
		</div>
	</div>
{/if}
