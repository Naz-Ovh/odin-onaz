package main

import "core:fmt"
import "onaz:db"
import "onaz:db/sqlite"

main :: proc() {
	file: sqlite.DB
	if err := sqlite.db_open_file_rw(&file, "app.db"); err != .None {
		fmt.eprintln("cannot open app.db:", err)
		return
	}
	c := db.Conn(&file)
	defer _ = db.close(c)
	if err := show_users(c, 1); err != .None {
		fmt.eprintln("query failed:", err)
	}
}
