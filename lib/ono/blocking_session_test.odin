package ono

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"

@(private = "file")
Blk_Sess_State :: struct {
	started:          sync.Sema,
	done:             sync.Sema,
	saw_cancelled:    int,
	get_after_cancel: int,
	set_after_cancel: int,
	iters:            int,
}

@(private = "file")
blk_sess_login :: proc(c: ^Ctx(Blk_Sess_State)) -> Res {
	if cancelled(c) {
		return err(499, "cancelled")
	}
	if !session_core.set(c, "aaa", "oldbbb") || !session_core.set(c, "user", "alice") || !session_core.set(c, "role", "admin") {
		return err(500, "set")
	}
	session_core.renew(c)
	return text(200, "in")
}

@(private = "file")
blk_sess_me :: proc(c: ^Ctx(Blk_Sess_State)) -> Res {
	user, uok := session_core.get(c, "user")
	role, rok := session_core.get(c, "role")
	if !uok {
		return err(401, "none")
	}
	if !rok {
		role = ""
	}
	return text(200, strings.concatenate({"user:", user, "|role:", role}, c.arena))
}

@(private = "file")
blk_sess_stable :: proc(c: ^Ctx(Blk_Sess_State)) -> Res {
	first, ok := session_core.get(c, "user")
	if !ok {
		return err(401, "none")
	}
	if !session_core.set(c, "aaa", "x") {
		return err(500, "set")
	}
	if first != "alice" {
		return text(500, strings.concatenate({"stale:", first}, c.arena))
	}
	return text(200, first)
}

@(private = "file")
blk_sess_remove :: proc(c: ^Ctx(Blk_Sess_State)) -> Res {
	session_core.remove(c, "role")
	if _, ok := session_core.get(c, "role"); ok {
		return err(500, "role still there")
	}
	user, ok := session_core.get(c, "user")
	if !ok {
		return err(500, "user gone")
	}
	return text(200, user)
}

@(private = "file")
blk_sess_destroy :: proc(c: ^Ctx(Blk_Sess_State)) -> Res {
	session_core.destroy(c)
	if _, ok := session_core.get(c, "user"); ok {
		return err(500, "destroy failed")
	}
	return text(200, "gone")
}

@(private = "file")
blk_sess_churn :: proc(c: ^Ctx(Blk_Sess_State)) -> Res {
	st := c.app
	sync.sema_post(&st.started)
	iters := 0
	for iters < 50_000_000 {
		if cancelled(c) {
			sync.atomic_store(&st.saw_cancelled, 1)
			break
		}
		_ = session_core.set(c, "k", "value")
		_, _ = session_core.get(c, "k")
		session_core.renew(c)
		if iters % 16 == 0 {
			session_core.remove(c, "k")
		}
		iters += 1
	}
	sync.atomic_store(&st.iters, iters)
	if cancelled(c) {
		if _, ok := session_core.get(c, "k"); ok {
			sync.atomic_store(&st.get_after_cancel, 1)
		}
		if session_core.set(c, "k", "no") {
			sync.atomic_store(&st.set_after_cancel, 1)
		}
		session_core.remove(c, "k")
		session_core.renew(c)
		session_core.destroy(c)
		if _, ok := session_core.get(c, "k"); ok {
			sync.atomic_store(&st.get_after_cancel, 1)
		}
	}
	sync.sema_post(&st.done)
	return text(200, "churn")
}

@(private = "file")
blk_sess_request :: proc(
	port: int,
	raw_line, cookie: string,
	cookie_out: ^[2048]u8,
) -> (res: Test_Response, cookie_len: int) {
	req_buf: [4096]u8 = ---
	raw: string
	if len(cookie) > 0 {
		raw = fmt.bprintf(req_buf[:], "%s\r\nCookie: %s\r\nConnection: close\r\n\r\n", raw_line, cookie)
	} else {
		raw = fmt.bprintf(req_buf[:], "%s\r\nConnection: close\r\n\r\n", raw_line)
	}
	res = raw_request(port, raw)
	if sc, ok := resp_header(&res, "Set-Cookie"); ok {
		val := sc
		if semi := strings.index_byte(val, ';'); semi >= 0 {
			val = val[:semi]
		}
		cookie_len = min(len(val), len(cookie_out))
		copy(cookie_out[:cookie_len], transmute([]u8)val)
	}
	return
}

@(test)
test_blocking_session_login_both_stores_real_sockets :: proc(t: ^testing.T) {
	secret := [32]u8{
		1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
		17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32,
	}
	for store in ([2]session_core.Store{.Cookie, .Memory}) {
		app := app_init(Blk_Sess_State, Blk_Sess_State{})
		use(&app, middleware.Session{store = store, secret = secret[:]})
		post_blocking(&app, "/login", blk_sess_login)
		get_blocking(&app, "/me", blk_sess_me)
		get_blocking(&app, "/stable", blk_sess_stable)
		get_blocking(&app, "/remove", blk_sess_remove)
		get_blocking(&app, "/destroy", blk_sess_destroy)
		rs, serr := start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, serr, .None) {
			app_destroy(&app)
			continue
		}
		cookie_buf: [2048]u8 = ---
		res, n := blk_sess_request(rs.port, "POST /login HTTP/1.1\r\nHost: x", "", &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "in")
		testing.expect(t, n > 0, "login did not set a session cookie")
		cookie := string(cookie_buf[:n])
		res, n = blk_sess_request(rs.port, "GET /me HTTP/1.1\r\nHost: x", cookie, &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "user:alice|role:admin")
		if n > 0 {
			cookie = string(cookie_buf[:n])
		}
		res, n = blk_sess_request(rs.port, "GET /stable HTTP/1.1\r\nHost: x", cookie, &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "alice")
		if n > 0 {
			cookie = string(cookie_buf[:n])
		}
		res, n = blk_sess_request(rs.port, "GET /remove HTTP/1.1\r\nHost: x", cookie, &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "alice")
		if n > 0 {
			cookie = string(cookie_buf[:n])
		}
		res, n = blk_sess_request(rs.port, "GET /me HTTP/1.1\r\nHost: x", cookie, &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "user:alice|role:")
		if n > 0 {
			cookie = string(cookie_buf[:n])
		}
		res, n = blk_sess_request(rs.port, "GET /destroy HTTP/1.1\r\nHost: x", cookie, &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "gone")
		if n > 0 {
			cookie = string(cookie_buf[:n])
		}
		res, _ = blk_sess_request(rs.port, "GET /me HTTP/1.1\r\nHost: x", cookie, &cookie_buf)
		testing.expect_value(t, res.status, 401)
		stop(&rs)
		app_destroy(&app)
	}
}

@(test)
test_blocking_session_time_limit_tight_loop_both_stores :: proc(t: ^testing.T) {
	secret := [32]u8{
		3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5, 8, 9, 7, 9, 3,
		2, 3, 8, 4, 6, 2, 6, 4, 3, 3, 8, 3, 2, 7, 9, 5,
	}
	for store in ([2]session_core.Store{.Cookie, .Memory}) {
		app := app_init(Blk_Sess_State, Blk_Sess_State{})
		use(&app, middleware.Session{store = store, secret = secret[:]}, middleware.Timeout{seconds = 1, message = "slow"})
		get_blocking(&app, "/churn", blk_sess_churn)
		rs, serr := start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, serr, .None) {
			app_destroy(&app)
			continue
		}
		res := raw_request(rs.port, "GET /churn HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
		testing.expect_value(t, res.status, 504)
		testing.expect_value(t, string(res.body[:res.body_len]), "slow")
		testing.expect(t, sync.sema_wait_with_timeout(&app.state.done, 2 * time.Second), "handler did not stop")
		testing.expect_value(t, sync.atomic_load(&app.state.saw_cancelled), 1)
		testing.expect_value(t, sync.atomic_load(&app.state.get_after_cancel), 0)
		testing.expect_value(t, sync.atomic_load(&app.state.set_after_cancel), 0)
		stop(&rs)
		app_destroy(&app)
	}
}

@(private = "file")
blk_sess_pass :: proc(c: ^Ctx(Blk_Sess_State)) -> Res {
	return next(c)
}

@(test)
test_blocking_session_functions_after_blocking_middleware :: proc(t: ^testing.T) {
	secret := [32]u8{
		5, 8, 2, 1, 1, 3, 4, 1, 4, 2, 1, 3, 2, 1, 2, 2,
		5, 8, 2, 1, 1, 3, 4, 1, 4, 2, 1, 3, 2, 1, 2, 2,
	}
	for store in ([2]session_core.Store{.Cookie, .Memory}) {
		app := app_init(Blk_Sess_State, Blk_Sess_State{})
		use(&app, blocking(blk_sess_pass), middleware.Session{store = store, secret = secret[:]})
		post(&app, "/login", blk_sess_login)
		get(&app, "/me", blk_sess_me)
		rs, serr := start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, serr, .None) {
			app_destroy(&app)
			continue
		}
		cookie_buf: [2048]u8 = ---
		res, n := blk_sess_request(rs.port, "POST /login HTTP/1.1\r\nHost: x", "", &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "in")
		testing.expect(t, n > 0, "login did not set a session cookie")
		cookie := string(cookie_buf[:n])
		res, _ = blk_sess_request(rs.port, "GET /me HTTP/1.1\r\nHost: x", cookie, &cookie_buf)
		testing.expect_value(t, res.status, 200)
		testing.expect_value(t, string(res.body[:res.body_len]), "user:alice|role:admin")
		stop(&rs)
		app_destroy(&app)
	}
}

@(test)
test_blocking_session_stop_during_tight_loop_both_stores :: proc(t: ^testing.T) {
	secret := [32]u8{
		2, 7, 1, 8, 2, 8, 1, 8, 2, 8, 4, 5, 9, 0, 4, 5,
		2, 3, 5, 3, 6, 0, 2, 8, 7, 4, 7, 1, 3, 5, 2, 6,
	}
	for store in ([2]session_core.Store{.Cookie, .Memory}) {
		app := app_init(Blk_Sess_State, Blk_Sess_State{})
		use(&app, middleware.Session{store = store, secret = secret[:]})
		get_blocking(&app, "/churn", blk_sess_churn)
		rs, serr := start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, serr, .None) {
			app_destroy(&app)
			continue
		}
		c, ok := client_dial(rs.port)
		if !testing.expect(t, ok) {
			stop(&rs)
			app_destroy(&app)
			continue
		}
		testing.expect(t, client_send_str(&c, "GET /churn HTTP/1.1\r\nHost: x\r\n\r\n"))
		if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.started, 2 * time.Second)) {
			client_close(&c)
			stop(&rs)
			app_destroy(&app)
			continue
		}
		stop(&rs)
		client_close(&c)
		testing.expect(t, sync.sema_wait_with_timeout(&app.state.done, 2 * time.Second), "handler did not stop")
		testing.expect_value(t, sync.atomic_load(&app.state.saw_cancelled), 1)
		app_destroy(&app)
	}
}
