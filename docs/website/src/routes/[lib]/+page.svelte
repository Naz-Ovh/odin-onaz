<script lang="ts">
	import CodeBlock from '#lib/components/CodeBlock.svelte';
	import { firstGuidePath, referenceHome } from '#lib/data.ts';
	import { inlinePlain } from '#lib/inline.ts';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	const landing = $derived(data.menu.landing);
	const startPath = $derived(firstGuidePath(data.menu) ?? `/${data.lib}/docs`);
	const headline = $derived(landing?.headline || data.menu.name);
	const text = $derived(landing?.text || data.menu.tagline);
</script>

<svelte:head>
	<title>{data.menu.name} · Onaz</title>
	<meta name="description" content={data.menu.tagline} />
</svelte:head>

<div class="container landing-page">
	<div class="landing-grid">
		<div class="landing-copy">
			<h1>{@html landing?.headlineHtml ?? headline}</h1>
			<p class="landing-text">{@html landing?.textHtml ?? text}</p>
			<p class="landing-links">
				<a class="btn btn-primary" href={startPath}>Start</a>
				<a class="btn btn-secondary" href={referenceHome(data.lib)}>Reference</a>
			</p>
		</div>
		{#if landing?.code}
			<div class="landing-code">
				<CodeBlock code={landing.code} lang="odin" html={landing.codeHtml} />
			</div>
		{/if}
	</div>

	{#if landing && landing.numbers.length}
		<dl class="landing-numbers">
			{#each landing.numbers as number (number.label)}
				<div>
					<dt>{inlinePlain(number.label)}</dt>
					<dd><strong>{inlinePlain(number.value)}</strong>{#if number.note} <span>{inlinePlain(number.note)}</span>{/if}</dd>
				</div>
			{/each}
		</dl>
	{/if}

	{#if landing?.drawing}
		<pre class="landing-drawing">{landing.drawing}</pre>
	{/if}

	{#if landing && (landing.does.length || landing.does_not.length)}
		<div class="landing-lists">
			{#if landing.does.length}
				<section>
					<h2>What it does</h2>
					<ul>
						{#each landing.does as item, index (index)}
							<li>{@html landing.doesHtml?.[index] ?? item}</li>
						{/each}
					</ul>
				</section>
			{/if}
			{#if landing.does_not.length}
				<section>
					<h2>What it does not do</h2>
					<ul>
						{#each landing.does_not as item, index (index)}
							<li>{@html landing.doesNotHtml?.[index] ?? item}</li>
						{/each}
					</ul>
				</section>
			{/if}
		</div>
	{/if}
</div>
