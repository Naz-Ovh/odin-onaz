import { highlightCode } from '$lib/highlight';
import { allPackages } from '$lib/server/data';
import type { PageServerLoad } from './$types';

interface Preview {
	label: string;
	file: string;
	code: string;
	html: string;
}

const PREVIEWS: Omit<Preview, 'html'>[] = [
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
  if e := io.loop_init(&l); e != nil {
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
if err == nil {
  rows, qerr := db.query_all(c, "SELECT id FROM t")
  if qerr == nil {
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
if err.code != nil {
  // err.line, err.col, err.offset, err.code, err.msg
}
text, ok := yaml.emit(&tree, yaml.EMIT_DEFAULT, allocator)
defer delete(text)
_ = ok`
	}
];

export const load: PageServerLoad = () => {
	const previews: Preview[] = PREVIEWS.map((preview) => ({
		...preview,
		html: highlightCode(preview.code, 'odin')
	}));
	return {
		previews,
		totalPackages: allPackages().length
	};
};
