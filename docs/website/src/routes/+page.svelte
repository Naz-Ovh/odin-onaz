<script lang="ts">
	import CodeBlock from '#lib/components/CodeBlock.svelte';
	import CopyButton from '#lib/components/CopyButton.svelte';
	import Icon from '#lib/components/Icon.svelte';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	const command = '-collection:onaz=/path/to/odin-onaz/lib';
	let activePreview = $state(0);
	const activePreviewData = $derived(data.previews[activePreview] ?? data.previews[0]);

	const terminalText = [
		'# Onaz',
		'',
		'Performance and low-RAM Odin library collection.',
		'',
		'## Documentation',
		'',
		'### Start Here (start)',
		'- Overview [overview]: What Onaz is, the design pillars, and where to start reading.',
		'- Paradigm [paradigm]: Onaz\u2019s identity, ownership model, UI frame contract, sans-I/O split and do/don\u2019t rules.',
		'- Quickstart [quickstart]: Clone or add Onaz to an Odin project, run the playground, and run the repository gates.',
		'',
		'### Core Guides (guides)',
		'- UI [ui]: The headless onaz:ui core, Precision Compact theme tokens, overlays and the frame contract.',
		'- Networking [net]: Sans-I/O protocol cores and thin drivers: loop, HTTP, WebSocket, SSH, SFTP and supporting packages.',
		'- Databases [db]: The shared onaz:db tagged-union SQL layer and the SQLite, PostgreSQL, MySQL and Turso drivers.'
	].join('\n');
</script>

<svelte:head>
	<title>Onaz — Performance and low-RAM Odin library collection</title>
	<meta name="description" content={data.siteData.site.tagline} />
</svelte:head>

<div class="landing">
	<section class="hero">
		<div class="container hero-grid">
			<div class="hero-copy">
				<h1>Lightning-fast, low-resource Odin library with no hidden machinery.</h1>
				<p class="hero-lead">
					Onaz is a collection of {data.totalPackages} independent packages for UI, networking, databases,
					encoding, cryptography, and packaging. Caller-owned memory, sans-I/O cores, and staged frames keep
					every byte and syscall visible.
				</p>
				<div class="hero-ctas">
					<a class="btn btn-primary" href="/docs">Read the Docs <Icon name="arrow-right" size={15} /></a>
					<a class="btn btn-secondary" href="/packages">Explore {data.totalPackages} Packages</a>
				</div>
				<div class="cmd-chip">
					<span class="cmd-label">Collection flag</span>
					<code>{command}</code>
					<CopyButton text={command} label="Copy collection flag" />
				</div>
				<ul class="lib-cards" aria-label="Key libraries">
					{#each data.cards as card (card.id)}
						<li class="lib-{card.id}">
							<a class="lib-card" href={card.home}>
								<span class="lib-card-name">{card.name}</span>
								<span class="lib-card-use">{card.use}</span>
							</a>
						</li>
					{/each}
				</ul>
			</div>

			<div class="hero-preview">
				<div class="tabs">
					<div class="tabs-bar" role="group" aria-label="Odin code examples">
						{#each data.previews as preview, index}
							<button
								type="button"
								class="tab-btn"
								aria-pressed={activePreview === index}
								onclick={() => (activePreview = index)}
							>
								{preview.label}
							</button>
						{/each}
					</div>
					{#if activePreviewData}
						<CodeBlock
							code={activePreviewData.code}
							lang="odin"
							title={activePreviewData.file}
							html={activePreviewData.html}
						/>
					{/if}
				</div>
			</div>
		</div>
	</section>

	<section class="section">
		<div class="container">
			<h2>Measured, not estimated.</h2>
			<p class="section-lead">
				Numbers come from the dated benchmark tools in tools/bench_* on the published reference machine.
				<a href="/docs/reference/benchmarks">Benchmark methodology</a>
			</p>
			<dl class="proof-list">
				<div>
					<dt>Idle TCP loop per endpoint</dt>
					<dd>64 B/conn <span>bench_loop · 10,000 idle loopback connections</span></dd>
				</div>
				<div>
					<dt>HTTP server on 4 loops</dt>
					<dd>5.78M req/s <span>bench_http_server · keep-alive, pipeline 16</span></dd>
				</div>
				<div>
					<dt>YAML 1.2 parser, DOM</dt>
					<dd>268 MB/s <span>bench_encoding · 135 KB, 1,000 entries</span></dd>
				</div>
				<div>
					<dt>Independent packages</dt>
					<dd>{data.totalPackages} <span>across the areas below</span></dd>
				</div>
			</dl>
		</div>
	</section>

	<section class="section">
		<div class="container">
			<h2>Libraries</h2>
			<p class="section-lead">Each key library has its own landing page and docs.</p>
			<ul class="lib-rows">
				{#each data.siteData.libraries as lib}
					<li class="lib-row lib-{lib.id}">
						<a class="lib-row-name" href={lib.home}>{lib.name}</a>
						<span class="lib-row-tagline">{lib.tagline}</span>
						<a class="lib-row-link" href={lib.docs}>Docs <Icon name="arrow-right" size={14} /></a>
					</li>
				{/each}
			</ul>
		</div>
	</section>

	<section class="section">
		<div class="container">
			<h2>Built around explicit contracts.</h2>
			<p class="section-lead">
				The same rules run through every package: no hidden threads, no surprise allocation, and no passive work
				while idle. <a href="/docs/paradigm">Read the paradigm</a>
			</p>
			<dl class="plain-list">
				<div>
					<dt>Caller-owned memory</dt>
					<dd>
						Storage is passed in slabs, buffers, or arenas. Library packages never use context.temp_allocator
						or allocate behind your back.
					</dd>
				</div>
				<div>
					<dt>Sans-I/O cores, thin drivers</dt>
					<dd>
						Protocol, parser, and codec cores own no sockets, threads, or clocks. Drivers connect them to
						onaz:net/loop or core:net.
					</dd>
				</div>
				<div>
					<dt>Staged UI frames</dt>
					<dd>
						Immediate-style calls build a retained tree. Layout, hit-test, and paint run once per frame, and
						side effects wait for a committed frame_end.
					</dd>
				</div>
				<div>
					<dt>Zero idle cost</dt>
					<dd>
						Block on OS events, allocate work state on demand, and release it when done. Nothing polls or
						sleeps in the background.
					</dd>
				</div>
			</dl>
		</div>
	</section>

	<section class="section">
		<div class="container terminal-grid">
			<div>
				<h2>Human docs, terminal docs, LLM docs — one catalog.</h2>
				<p>
					The canonical YAML catalog renders to this site, the <code>onaz docs</code> CLI, and compact
					llms.txt files. Search pages, inspect packages, or hand the whole manual to an agent without
					leaving the terminal.
				</p>
				<p class="terminal-links">
					<a class="btn btn-secondary" href="/docs/reference/agents">CLI and agent guide</a>
					<a class="btn btn-secondary" href="/llms.txt">llms.txt</a>
					<a class="btn btn-secondary" href="/llms-full.txt">llms-full.txt</a>
				</p>
			</div>
			<div class="terminal-card">
				<div class="terminal-bar"><span>onaz docs</span><span>terminal output</span></div>
				<pre class="terminal-body"><span class="terminal-prompt">$ onaz docs</span>
{terminalText}</pre>
			</div>
		</div>
	</section>
</div>
