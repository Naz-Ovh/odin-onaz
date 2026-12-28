package main

import "core:fmt"
import "onaz:db"

User :: struct {
	id:   i64    `db:"id"`,
	name: string `db:"name"`,
}

// Works the same on SQLite, PostgreSQL, MySQL and Turso.
show_users :: proc(c: db.Conn, from: i64) -> db.Error {
	SQL :: "SELECT id, name FROM users WHERE id >= ?"

	users := db.query_all_struct(User, c, SQL, {from}) or_return
	defer db.free_owned_structs(User, users)

	for user in users {
		fmt.println(user.id, user.name)
	}
	return .None
}
