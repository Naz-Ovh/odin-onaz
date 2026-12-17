// Cross-driver compatibility, transaction/savepoint, and SQL-injection test endpoints.
package main

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import db "onaz:db"

Compat_Result :: struct {
	driver:     string,
	mode:       string,
	enabled:    bool,
	passed:     bool,
	steps_ok:   int,
	elapsed_us: i64,
	err_msg:    string,
}

backend_run_tx_test :: proc(slot: ^Backend_Slot, base_id: i64, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.requests += 1
	tx, berr := db.tx_begin(slot.conn)
	if berr != .None {
		slot.errors += 1
		return false, "tx_begin failed"
	}
	if _, e1 := db.exec_params(
		slot.conn,
		INSERT_ITEM_SQL,
		db.Param(base_id),
		db.Param(string("tx-outer")),
		db.Param(i64(11)),
		db.Param(string("outer")),
	); e1 != .None {
		_ = db.tx_rollback(&tx)
		slot.errors += 1
		return false, "outer insert failed"
	}
	if sp_err := db.tx_savepoint(&tx, "sp1"); sp_err != .None {
		_ = db.tx_rollback(&tx)
		slot.errors += 1
		return false, "savepoint failed"
	}
	if _, e2 := db.exec_params(
		slot.conn,
		INSERT_ITEM_SQL,
		db.Param(base_id + 1),
		db.Param(string("tx-inner")),
		db.Param(i64(22)),
		db.Param(nil),
	); e2 != .None {
		_ = db.tx_rollback(&tx)
		slot.errors += 1
		return false, "inner insert failed"
	}
	if rb_err := db.tx_rollback_to(&tx, "sp1"); rb_err != .None {
		_ = db.tx_rollback(&tx)
		slot.errors += 1
		return false, "rollback_to failed"
	}
	if rel_err := db.tx_release(&tx, "sp1"); rel_err != .None {
		_ = db.tx_rollback(&tx)
		slot.errors += 1
		return false, "release savepoint failed"
	}
	if cm_err := db.tx_commit(&tx); cm_err != .None {
		_ = db.tx_rollback(&tx)
		slot.errors += 1
		return false, "commit failed"
	}
	p1 := db.Param(base_id)
	outer_row, q1 := db.query_one_struct(Item, slot.conn, GET_ITEM_SQL, []db.Param{p1}, db.Scan_Options{strict_columns = true}, allocator)
	if q1 != .None {
		slot.errors += 1
		return false, "outer row missing after commit"
	}
	db.free_owned_struct(Item, &outer_row, allocator)
	p2 := db.Param(base_id + 1)
	inner_row, q2 := db.query_one_struct(Item, slot.conn, GET_ITEM_SQL, []db.Param{p2}, db.Scan_Options{strict_columns = true}, allocator)
	if q2 == .None {
		db.free_owned_struct(Item, &inner_row, allocator)
		_, _ = db.exec_params(slot.conn, DELETE_ITEM_SQL, p1)
		_, _ = db.exec_params(slot.conn, DELETE_ITEM_SQL, p2)
		slot.errors += 1
		return false, "savepoint rolled-back row leaked into table"
	}
	_, _ = db.exec_params(slot.conn, DELETE_ITEM_SQL, p1)
	return true, ""
}

backend_run_sqli_test :: proc(slot: ^Backend_Slot, base_id: i64, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	sync.mutex_lock(&slot.mu)
	defer sync.mutex_unlock(&slot.mu)
	slot.requests += 1
	payloads := [3]string{
		"'; DROP TABLE api_items; --",
		"' OR '1'='1",
		"Robert'); DROP TABLE api_items;--",
	}
	for payload, idx in payloads {
		id := base_id + i64(idx)
		if _, err := db.exec_params(
			slot.conn,
			INSERT_ITEM_SQL,
			db.Param(id),
			db.Param(payload),
			db.Param(i64(idx + 1)),
			db.Param(payload),
		); err != .None {
			slot.errors += 1
			return false, "parameterized sqli insert failed"
		}
		p := db.Param(id)
		got, qerr := db.query_one_struct(Item, slot.conn, GET_ITEM_SQL, []db.Param{p}, db.Scan_Options{strict_columns = true, validate_utf8 = true}, allocator)
		if qerr != .None {
			_, _ = db.exec_params(slot.conn, DELETE_ITEM_SQL, p)
			slot.errors += 1
			return false, "sqli row readback failed"
		}
		note_val, has_note := got.note.(string)
		matched := got.name == payload && has_note && note_val == payload
		db.free_owned_struct(Item, &got, allocator)
		_, _ = db.exec_params(slot.conn, DELETE_ITEM_SQL, p)
		if !matched {
			slot.errors += 1
			return false, "sqli payload mutated"
		}
	}
	drv: db.Driver
	switch slot.id {
	case .Sqlite:
		drv = .SQLite
	case .Turso:
		drv = .Turso
	case .Postgres:
		drv = .Postgres
	case .Mysql:
		drv = .MySQL
	}
	q_ident, ierr := db.quote_ident(drv, "api\"items`x", allocator)
	if ierr != .None {
		slot.errors += 1
		return false, "quote_ident failed"
	}
	delete(q_ident, allocator)
	q_lit, lerr := db.quote_literal(drv, payloads[0], allocator)
	if lerr != .None {
		slot.errors += 1
		return false, "quote_literal failed"
	}
	delete(q_lit, allocator)
	return true, ""
}

@(private)
compat_run_slot :: proc(app: ^App_State, slot: ^Backend_Slot, base_id: i64, out: ^[4]Compat_Result, idx: int) {
	res := Compat_Result{
		driver = slot.slug,
		mode = slot.mode,
		enabled = slot.enabled,
	}
	if !slot.enabled {
		res.passed = true
		out[idx] = res
		return
	}
	start := time.tick_now()
	defer {
		res.elapsed_us = i64(time.duration_microseconds(time.tick_since(start)))
		out[idx] = res
	}
	item := Item_Input{
		id = base_id,
		has_id = true,
		name = "compat-init",
		has_name = true,
		value = 100,
		has_value = true,
		note = string("compat"),
	}
	if e1 := backend_create_item(slot, item); e1 != .None {
		res.err_msg = "create failed"
		return
	}
	res.steps_ok += 1

	got, e2 := backend_get_item(slot, base_id, app.allocator)
	if e2 != .None || got.name != "compat-init" || got.value != 100 {
		if e2 == .None {
			db.free_owned_struct(Item, &got, app.allocator)
		}
		_, _ = backend_delete_item(slot, base_id)
		res.err_msg = "get failed"
		return
	}
	db.free_owned_struct(Item, &got, app.allocator)
	res.steps_ok += 1

	upd := Item_Input{name = "compat-updated", has_name = true, value = 250, has_value = true, note = nil}
	ufound, e3 := backend_update_item(slot, base_id, upd)
	if e3 != .None || !ufound {
		_, _ = backend_delete_item(slot, base_id)
		res.err_msg = "update failed"
		return
	}
	res.steps_ok += 1

	rows, e4 := backend_list_items(slot, app.allocator)
	if e4 != .None {
		_, _ = backend_delete_item(slot, base_id)
		res.err_msg = "list failed"
		return
	}
	found_in_list := false
	for r in rows {
		if r.id == base_id && r.name == "compat-updated" && r.value == 250 {
			found_in_list = true
		}
	}
	db.free_owned_structs(Item, rows, app.allocator)
	if !found_in_list {
		_, _ = backend_delete_item(slot, base_id)
		res.err_msg = "updated item missing from list"
		return
	}
	res.steps_ok += 1

	tx_ok, tx_msg := backend_run_tx_test(slot, base_id + 1, app.allocator)
	if !tx_ok {
		_, _ = backend_delete_item(slot, base_id)
		res.err_msg = tx_msg
		return
	}
	res.steps_ok += 1

	sqli_ok, sqli_msg := backend_run_sqli_test(slot, base_id + 3, app.allocator)
	if !sqli_ok {
		_, _ = backend_delete_item(slot, base_id)
		res.err_msg = sqli_msg
		return
	}
	res.steps_ok += 1

	dfound, e5 := backend_delete_item(slot, base_id)
	if e5 != .None || !dfound {
		res.err_msg = "delete failed"
		return
	}
	res.steps_ok += 1
	res.passed = true
}

app_run_compat :: proc(app: ^App_State, allocator := context.allocator) -> (all_ok: bool, json_body: string) {
	base := i64(900_000_000) + sync.atomic_add(&app.compat_seq, 10)
	results: [4]Compat_Result
	for i in 0 ..< len(app.slots) {
		compat_run_slot(app, &app.slots[i], base, &results, i)
	}
	all_ok = true
	for r in results {
		if r.enabled && !r.passed {
			all_ok = false
		}
	}
	b := strings.builder_make(0, 512, allocator)
	fmt.sbprintf(&b, "{{\"all_passed\":%v,\"drivers\":[", all_ok)
	for r, idx in results {
		if idx > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(
			&b,
			"{{\"driver\":%q,\"mode\":%q,\"enabled\":%v,\"passed\":%v,\"steps_ok\":%d,\"elapsed_us\":%d,\"error\":%q}}",
			r.driver, r.mode, r.enabled, r.passed, r.steps_ok, r.elapsed_us, r.err_msg,
		)
	}
	strings.write_string(&b, "]}")
	return all_ok, strings.to_string(b)
}
