<script lang="ts">
	let { to, absoluteTo }: { to: string; absoluteTo: string } = $props();
</script>

<svelte:head>
	<title>Redirecting to {to} · Onaz</title>
	<meta http-equiv="refresh" content="0;url={to}" />
	<link rel="canonical" href={absoluteTo} />
	<meta name="robots" content="noindex" />
</svelte:head>

<div class="container redirect-page">
	<h1>Redirecting</h1>
	<p>This page moved to <a href={to}>{to}</a>.</p>
</div>
