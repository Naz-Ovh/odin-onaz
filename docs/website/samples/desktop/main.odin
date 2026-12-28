package main

import "onaz:ui"
import "onaz:ui/app"
import "onaz:ui/text_bridge"
import "onaz:ui/theme"

hello :: proc(r: ^app.Runner, win: ^app.Window) -> ui.Error {
	ui.label(&win.ctx, "Hello, world!")
	return nil
}

main :: proc() {
	look: theme.Theme
	theme.init(&look)
	font: text_bridge.Bridge
	if text_bridge.load(&font) != nil { return }
	defer text_bridge.unload(&font)

	r: app.Runner
	cfg := app.Runner_Config{theme = &look, cb = {build = hello}}
	cfg.text = text_bridge.iface(&font)
	if !app.runner_init(&r, cfg, context.allocator) { return }
	defer app.runner_destroy(&r)

	win := app.open_window(&r, {title = "Hello", width = 480, height = 320})
	if win != nil { app.run(&r) }
}
