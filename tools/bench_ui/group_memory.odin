// Group memory: static storage sizes of the UI core and default window.
package main

import "onaz:gfx/canvas"
import app "onaz:ui/app"
import ui "onaz:ui"

Memory_Sizes :: struct {
	node_bytes:          i64,
	context_bytes:       i64,
	window_storage:      i64,
	bytes_per_primitive: i64,
}

@(require_results)
memory_sizes :: proc() -> Memory_Sizes {
	node_bytes := i64(size_of(ui.Node))
	window_storage := i64(app.DEFAULT_NODES) * i64(size_of(ui.Node)) +
		2 * i64(app.DEFAULT_STRINGS) +
		i64(app.DEFAULT_DAMAGE) * i64(size_of(canvas.Rect)) +
		i64(app.DEFAULT_ANIMS) * i64(size_of(ui.Anim_Entry))
	return Memory_Sizes{
		node_bytes          = node_bytes,
		context_bytes       = i64(size_of(ui.Context)),
		window_storage      = window_storage,
		bytes_per_primitive = window_storage / i64(app.DEFAULT_NODES),
	}
}

memory_row :: proc(name: string, value: i64, filter: string, results: ^[dynamic]Result) {
	row := result_make("%s", name)
	row.bytes = value
	if contains_text(result_name(&row), filter) {
		append(results, row)
	}
}

run_memory_cases :: proc(filter: string, results: ^[dynamic]Result) {
	sizes := memory_sizes()
	memory_row("memory/node_size", sizes.node_bytes, filter, results)
	memory_row("memory/context_size", sizes.context_bytes, filter, results)
	memory_row("memory/window_storage", sizes.window_storage, filter, results)
	memory_row("memory/bytes_per_primitive", sizes.bytes_per_primitive, filter, results)
}
