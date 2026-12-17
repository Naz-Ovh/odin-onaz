<script lang="ts">
	import {
		getGuidePage,
		packageGroups,
		packages,
		pageHref,
		site,
		totalPackages
	} from '$lib/docs';
	import type { Page } from '$lib/docs';
	import CodeBlock from '$lib/components/CodeBlock.svelte';
	import CopyButton from '$lib/components/CopyButton.svelte';
	import Icon from '$lib/components/Icon.svelte';

	const command = '-collection:onaz=/path/to/odin-onaz/lib';
	const wasmSafeCount = packages.filter((pkg) => pkg.wasm_safe).length;

	const previews = [
		{
			label: 'Canvas / UI',
			file: 'ui.odin',
			code: `import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

th: theme.Theme
theme.init(&th)
nodes: [256]ui.Node
strings_a: [8192]u8
strings_b: [8192]u8
damage: [16]canvas.Rect
pixels: [800 * 600]u32

ctx: ui.Context
cfg := ui.Config{
  nodes = nodes[:], strings_a = strings_a[:], strings_b = strings_b[:],
  damage = damage[:], theme = &th, text = my_text_iface,
}
if err := ui.context_init(&ctx, cfg); err != nil { return }
surface := canvas.canvas_make(pixels[:], 800, 600, 800)
_ = ui.frame_begin(&ctx, surface, 800, 600, 1000)
_ = ui.column(&ctx, "root", {gap = 8, pad = 8})
clicked, _ := ui.button(&ctx, "go", "Go")
_ = ui.end(&ctx)
committed, _ := ui.frame_end(&ctx)
_ = clicked && committed`
		},
		{
			label: 'HTTP / Loop',
			file: 'loop.odin',
			code: `import "core:net"
import io "onaz:net/loop"

serve :: proc() -> (err: io.Error) {
  l: io.Loop
  if e := io.loop_init(&l); e != .None {
    return e
  }
  defer io.loop_destroy(&l)
  ep := net.Endpoint{address = net.IP4_Loopback, port = 8080}
  _ = io.echo_server(&l, ep) or_return
  return io.loop_run(&l)
}

// HTTP/1.1 client in onaz:net/http:
// body, err := http.get("https://example.com/")`
		},
		{
			label: 'Unified DB',
			file: 'items.odin',
			code: `import "onaz:db"

// c is a db.Conn opened through one of the four drivers.
err := db.exec(c, "CREATE TABLE IF NOT EXISTS t (id INTEGER PRIMARY KEY)")
if err == .None {
  rows, qerr := db.query_all(c, "SELECT id FROM t")
  if qerr == .None {
    defer db.rows_destroy(rows)
  }
}

// One tagged-union layer over sqlite, postgres, mysql and turso.`
		},
		{
			label: 'YAML',
			file: 'yaml_example.odin',
			code: `import yaml "onaz:encoding/yaml"

tree, err := yaml.parse(src, yaml.OPTS_DEFAULT, allocator)
defer yaml.tree_destroy(&tree)
if err.code != .None {
  // err.line, err.col, err.offset, err.code, err.msg
}
text, ok := yaml.emit(&tree, yaml.EMIT_DEFAULT, allocator)
defer delete(text)
_ = ok`
		}
	];

	let activePreview = $state(0);
	const activePreviewData = $derived(previews[activePreview] ?? previews[0]);

	const groupCards = packageGroups.map((group) => {
		const guides = Array.from(new Set(group.packages.map((pkg) => pkg.guide).filter(Boolean)))
			.map((key) => getGuidePage(key))
			.filter((page): page is Page => Boolean(page));
		return { group, guides };
	});

	const terminalLines = [
		'# Onaz',
		'',
		'Performance and low-RAM Odin library collection.',
		'',
		'## Documentation',
		'',
		'### Start Here (start)',
		'- Overview [overview]: What Onaz is, the design pillars, and where to start reading.',
		"- Paradigm [paradigm]: Onaz's identity, ownership model, UI frame contract, sans-I/O split and do/don't rules.",
		'- Quickstart [quickstart]: Clone or add Onaz to an Odin project, run the playground, and run the repository gates.',
		'',
		'### Core Guides (guides)',
		'- UI [ui]: The headless onaz:ui core, Precision Compact theme tokens, overlays and the frame contract.',
		'- Networking [net]: Sans-I/O protocol cores and thin drivers: loop, HTTP, WebSocket, SSH, SFTP and supporting packages.',
		'- Databases [db]: The shared onaz:db tagged-union SQL layer and the SQLite, PostgreSQL, MySQL and Turso drivers.'
	];
	const terminalText = terminalLines.join('\n');
</script>

<svelte:head>
	<title>Onaz — Performance and low-RAM Odin library collection</title>
	<meta name="description" content={site.tagline} />
</svelte:head>

<div class="landing">
	<section class="hero">
		<div class="container hero-grid">
			<div class="hero-copy">
				<h1 class="hero-title">Lightning-fast, low-resource Odin library with no hidden machinery.</h1>
				<p class="hero-lead">
					Onaz is a collection of {totalPackages} independent packages for UI, networking, databases, encoding,
					cryptography, and packaging. Caller-owned memory, sans-I/O cores, and staged frames keep every byte
					and syscall visible.
				</p>
				<div class="hero-ctas">
					<a class="btn btn-primary" href="/docs">
						Read the Docs
						<Icon name="arrow-right" size={15} />
					</a>
					<a class="btn btn-secondary" href="/packages">
						Explore {totalPackages} Packages
						<Icon name="arrow-right" size={15} />
					</a>
				</div>
				<div class="cmd-chip">
					<span class="cmd-label">Collection flag</span>
					<code>{command}</code>
					<CopyButton text={command} label="Copy collection flag" />
				</div>
			</div>

			<div class="hero-preview">
				<div class="preview-panel">
					<div class="preview-tabs" role="group" aria-label="Odin code examples">
						{#each previews as preview, index}
							<button
								type="button"
								class="preview-tab"
								aria-pressed={activePreview === index}
								onclick={() => (activePreview = index)}
							>
								{preview.label}
							</button>
						{/each}
					</div>
					<div class="preview-meta">
						<span class="preview-file">{activePreviewData.file}</span>
						<CopyButton text={activePreviewData.code} label="Copy example code" />
					</div>
					<div class="preview-code">
						<CodeBlock code={activePreviewData.code} lang="odin" chrome={false} />
					</div>
				</div>
			</div>
		</div>
	</section>

	<section class="section">
		<div class="container">
			<div class="section-head">
				<div>
					<h2 class="section-title">Measured, not estimated.</h2>
					<p class="section-lead">
						Numbers come from the dated benchmark tools in tools/bench_* on the published reference machine.
					</p>
				</div>
				<a class="text-link" href="/docs/reference/benchmarks">
					Benchmark methodology
					<Icon name="arrow-right" size={14} />
				</a>
			</div>
			<div class="proof-grid">
				<div class="proof-cell">
					<div class="proof-value">64 B<span class="proof-unit">/conn</span></div>
					<div class="proof-label">Idle TCP loop per endpoint</div>
					<div class="proof-note">bench_loop · 10,000 idle loopback connections</div>
				</div>
				<div class="proof-cell">
					<div class="proof-value">5.78M<span class="proof-unit">req/s</span></div>
					<div class="proof-label">HTTP server on 4 loops</div>
					<div class="proof-note">bench_http_server · keep-alive, pipeline 16</div>
				</div>
				<div class="proof-cell">
					<div class="proof-value">268 MB/s</div>
					<div class="proof-label">YAML 1.2 parser, DOM</div>
					<div class="proof-note">bench_encoding · 135 KB, 1,000 entries</div>
				</div>
				<div class="proof-cell">
					<div class="proof-value">{totalPackages}</div>
					<div class="proof-label">Independent packages</div>
					<div class="proof-note">{packageGroups.length} areas · {wasmSafeCount} WASM-safe</div>
				</div>
			</div>
		</div>
	</section>

	<section class="section band-surface">
		<div class="container">
			<div class="section-head">
				<div>
					<h2 class="section-title">Built around explicit contracts.</h2>
					<p class="section-lead">
						The same rules run through every package: no hidden threads, no surprise allocation, and no passive
						work while idle.
					</p>
				</div>
				<a class="text-link" href="/docs/paradigm">
					Read the paradigm
					<Icon name="arrow-right" size={14} />
				</a>
			</div>
			<div class="philosophy-grid">
				<article class="philosophy-card">
					<span class="philosophy-icon"><Icon name="layers" size={16} /></span>
					<h3>Caller-owned memory</h3>
					<p>
						Storage is passed in slabs, buffers, or arenas. Library packages never use context.temp_allocator or
						allocate behind your back.
					</p>
				</article>
				<article class="philosophy-card">
					<span class="philosophy-icon"><Icon name="split" size={16} /></span>
					<h3>Sans-I/O cores, thin drivers</h3>
					<p>
						Protocol, parser, and codec cores own no sockets, threads, or clocks. Drivers connect them to
						onaz:net/loop or core:net.
					</p>
				</article>
				<article class="philosophy-card">
					<span class="philosophy-icon"><Icon name="frame" size={16} /></span>
					<h3>Staged UI frames</h3>
					<p>
						Immediate-style calls build a retained tree. Layout, hit-test, and paint run once per frame, and
						side effects wait for a committed frame_end.
					</p>
				</article>
				<article class="philosophy-card">
					<span class="philosophy-icon"><Icon name="zap" size={16} /></span>
					<h3>Zero idle cost</h3>
					<p>
						Block on OS events, allocate work state on demand, and release it when done. Nothing polls or sleeps
						in the background.
					</p>
				</article>
			</div>
		</div>
	</section>

	<section class="section">
		<div class="container terminal-grid">
			<div class="terminal-copy">
				<h2 class="section-title">Human docs, terminal docs, LLM docs — one catalog.</h2>
				<p>
					The canonical YAML catalog renders to this site, the <code class="inline-code">onaz docs</code> CLI, and
					compact llms.txt files. Search pages, inspect packages, or hand the whole manual to an agent without
					leaving the terminal.
				</p>
				<div class="terminal-links">
					<a class="btn btn-secondary btn-sm" href="/docs/reference/agents">CLI and agent guide</a>
					<a class="btn btn-secondary btn-sm" href="/llms.txt">llms.txt</a>
					<a class="btn btn-secondary btn-sm" href="/llms-full.txt">llms-full.txt</a>
				</div>
			</div>
			<div class="terminal-card">
				<div class="terminal-bar"><span>onaz docs</span><span>terminal output</span></div>
				<pre class="terminal-body"><span class="terminal-prompt">$ onaz docs</span>
{terminalText}</pre>
			</div>
		</div>
	</section>

	<section class="section band-surface">
		<div class="container">
			<div class="section-head">
				<div>
					<h2 class="section-title">Package areas</h2>
					<p class="section-lead">
						Browse all {totalPackages} packages across {packageGroups.length} areas, or filter the catalog by group,
						platform, or WASM safety.
					</p>
				</div>
				<a class="text-link" href="/packages">
					All packages
					<Icon name="arrow-right" size={14} />
				</a>
			</div>
			<div class="group-grid">
				{#each groupCards as { group, guides }}
					<article class="group-card">
						<div class="group-card-head">
							<a class="group-card-title" href={'/packages?group=' + group.id}>{group.title}</a>
							<span class="group-count">{group.packages.length} packages</span>
						</div>
						<p class="group-card-desc">{group.description}</p>
						<div class="group-card-actions">
							<a class="btn btn-secondary btn-sm" href={'/packages?group=' + group.id}>
								Browse area
								<Icon name="arrow-right" size={13} />
							</a>
							{#each guides as guide}
								<a class="group-guide-link" href={pageHref(guide)}>Guide: {guide.title}</a>
							{/each}
						</div>
					</article>
				{/each}
			</div>
		</div>
	</section>
</div>
