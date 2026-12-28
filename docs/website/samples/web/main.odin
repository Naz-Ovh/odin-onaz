package main

import "core:fmt"
import "onaz:ono"

App :: struct {}

Item :: struct {
	id:   i64    `json:"id"`,
	name: string `json:"name"`,
}

// A bad id answers 400 by itself.
get_item :: proc(c: ^ono.Ctx(App)) -> ono.Res {
	id := ono.param_i64(c, "id") or_return
	return ono.json(c, 200, Item{id = id, name = "book"})
}

main :: proc() {
	app := ono.app_init(App, App{})
	defer ono.app_destroy(&app)
	ono.get(&app, "/items/:id", get_item)
	if err := ono.listen(&app, "127.0.0.1", 8080); err != .None {
		fmt.eprintln("cannot serve:", err)
	}
}
