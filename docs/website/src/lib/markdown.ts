// Plain Markdown text for the Copy for AI button on docs and reference pages.
import type { Block, PageData, ReferenceData, TreeNode } from './data';

function treeLines(nodes: TreeNode[], depth: number, out: string[]): void {
	for (const node of nodes) {
		out.push(`${'  '.repeat(depth)}- ${node.name}`);
		treeLines(node.children ?? [], depth + 1, out);
	}
}

function blockLines(block: Block, out: string[]): void {
	switch (block.type) {
		case 'heading':
			out.push(`${'#'.repeat(Math.min(block.level + 1, 6))} ${block.text}`, '');
			break;
		case 'paragraph':
			out.push(block.text, '');
			break;
		case 'bullets':
			for (const item of block.items) out.push(`- ${item}`);
			out.push('');
			break;
		case 'code':
			out.push('```' + (block.lang || ''), block.code, '```', '');
			break;
		case 'callout':
			if (block.title) out.push(`> ${block.title}`);
			out.push(`> ${block.body}`, '');
			break;
		case 'tabs':
			for (const item of block.items) {
				out.push(`## ${item.label}`, '');
				for (const child of item.blocks) blockLines(child, out);
			}
			break;
		case 'steps':
			for (const item of block.items) {
				out.push(`## ${item.title}`, '');
				for (const child of item.blocks) blockLines(child, out);
			}
			break;
		case 'table': {
			out.push(`| ${block.headers.join(' | ')} |`);
			out.push(`| ${block.headers.map(() => '---').join(' | ')} |`);
			for (const row of block.rows) out.push(`| ${row.join(' | ')} |`);
			out.push('');
			break;
		}
		case 'file_tree': {
			const lines: string[] = [];
			treeLines(block.nodes, 0, lines);
			out.push('```text', lines.join('\n'), '```', '');
			break;
		}
		case 'cards':
			for (const card of block.items) {
				out.push(`- [${card.title}](${card.href}): ${card.description}`);
			}
			out.push('');
			break;
		case 'accordions':
			for (const item of block.items) {
				out.push(`## ${item.title}`, '');
				for (const child of item.blocks) blockLines(child, out);
			}
			break;
		case 'do_dont':
			for (const item of block.items) {
				if (item.title) out.push(`### ${item.title}`, '');
				out.push('WRONG', '', '```' + (item.lang || ''), item.dont_code, '```', '');
				out.push('RIGHT', '', '```' + (item.lang || ''), item.do_code, '```', '');
				out.push(`Why: ${item.note}`, '');
			}
			break;
		case 'package_group':
			for (const pkg of block.packages ?? []) {
				out.push(`- [${pkg.title}](${pkg.path}): ${pkg.brief}`);
			}
			out.push('');
			break;
	}
}

// pageToMarkdown returns one docs page as plain Markdown.
export function pageToMarkdown(page: PageData): string {
	const out: string[] = [`# ${page.title}`, ''];
	if (page.brief) out.push(page.brief, '');
	for (const block of page.blocks) blockLines(block, out);
	return out.join('\n').trim() + '\n';
}

// referenceToMarkdown returns one reference page as plain Markdown.
export function referenceToMarkdown(ref: ReferenceData): string {
	const out: string[] = [`# ${ref.title}`, ''];
	if (ref.brief) out.push(ref.brief, '');
	out.push(`\`import "${ref.import}"\``, '');
	for (const group of ref.groups) {
		out.push(`## ${group.title}`, '');
		for (const sym of group.symbols) {
			out.push(`### ${ref.title}.${sym.name}`, '');
			out.push('```odin', sym.signature, '```', '');
			if (sym.does) out.push(sym.does, '');
			if (sym.fails) out.push(`Fails: ${sym.fails}`, '');
			if (sym.memory) out.push(`Memory: ${sym.memory}`, '');
			if (sym.thread) out.push(`Thread: ${sym.thread}`, '');
			if (sym.use) out.push(`Use: ${sym.use}`, '');
			if (sym.see) out.push(`See: ${sym.see}`, '');
			if (sym.trap) {
				out.push('WRONG', '', '```', sym.trap.wrong, '```', '');
				out.push('RIGHT', '', '```', sym.trap.right, '```', '');
				out.push(`Why: ${sym.trap.why}`, '');
			}
		}
	}
	return out.join('\n').trim() + '\n';
}
