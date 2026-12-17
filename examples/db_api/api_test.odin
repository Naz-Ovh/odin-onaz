// End-to-end HTTP compatibility and concurrent stress tests across all 4 DB drivers.
package main

import "core:fmt"
import "core:strings"
import "core:testing"

@(private)
test_http_call :: proc(
	t: ^testing.T,
	port: int,
	method: string,
	path: string,
	body: string,
	out: []u8,
) -> (status: u16, resp_body: string) {
	client: Mini_HTTP_Client
	defer mini_http_close(&client)
	if !mini_http_dial(&client, port) {
		testing.expect(t, false, "http dial failed")
		return 0, ""
	}
	st, n, ok := mini_http_exchange(&client, method, path, transmute([]u8)body, out)
	if !ok {
		testing.expect(t, false, "http exchange failed")
		return 0, ""
	}
	return st, string(out[:n])
}

@(test)
test_api_all_four_drivers_and_compat :: proc(t: ^testing.T) {
	app: App_State
	ok, msg := app_init(&app, Backend_Config{mock_net = true}, context.allocator)
	testing.expectf(t, ok, "app_init failed: %s", msg)
	if !ok {
		return
	}
	defer app_destroy(&app)

	sg: Server_Group
	started := start_api_server(&sg, &app, 0, 2, context.allocator)
	testing.expect(t, started, "server start")
	if !started {
		return
	}
	defer stop_api_server(&sg, context.allocator)

	buf: [8192]u8
	st, body := test_http_call(t, sg.port, "GET", "/health", "", buf[:])
	testing.expect_value(t, st, u16(200))
	testing.expect(t, strings.contains(body, `"sqlite"`) && strings.contains(body, `"turso"`), "health embedded")
	testing.expect(t, strings.contains(body, `"postgres"`) && strings.contains(body, `"mysql"`), "health wire")

	cst, cbody := test_http_call(t, sg.port, "GET", "/api/compat", "", buf[:])
	testing.expect_value(t, cst, u16(200))
	testing.expect(t, strings.contains(cbody, `"all_passed":true`), "all 4 drivers compat passed")

	drivers := [4]string{"sqlite", "turso", "postgres", "mysql"}
	cbuf: [256]u8
	gbuf: [256]u8
	txbuf: [256]u8
	sqbuf: [256]u8
	for drv in drivers {
		create_p := fmt.bprintf(cbuf[:], "/api/%s/items", drv)
		s1, b1 := test_http_call(t, sg.port, "POST", create_p, `{"id":42,"name":"alpha","value":77,"note":"hello"}`, buf[:])
		testing.expectf(t, s1 == 201 && strings.contains(b1, `"alpha"`), "%s create: %d %s", drv, s1, b1)

		get_p := fmt.bprintf(gbuf[:], "/api/%s/items/42", drv)
		s2, b2 := test_http_call(t, sg.port, "GET", get_p, "", buf[:])
		testing.expectf(t, s2 == 200 && strings.contains(b2, `"value":77`), "%s get: %d %s", drv, s2, b2)

		s3, b3 := test_http_call(t, sg.port, "PUT", get_p, `{"name":"beta","value":88,"note":null}`, buf[:])
		testing.expectf(t, s3 == 200 && strings.contains(b3, `"beta"`), "%s put: %d %s", drv, s3, b3)

		s4, b4 := test_http_call(t, sg.port, "GET", create_p, "", buf[:])
		testing.expectf(t, s4 == 200 && strings.contains(b4, `"count":1`), "%s list: %d %s", drv, s4, b4)

		tx_p := fmt.bprintf(txbuf[:], "/api/%s/tx-test", drv)
		s5, _ := test_http_call(t, sg.port, "POST", tx_p, "", buf[:])
		testing.expectf(t, s5 == 200, "%s tx-test: %d", drv, s5)

		sq_p := fmt.bprintf(sqbuf[:], "/api/%s/sqli-test", drv)
		s6, _ := test_http_call(t, sg.port, "POST", sq_p, "", buf[:])
		testing.expectf(t, s6 == 200, "%s sqli-test: %d", drv, s6)

		s7, _ := test_http_call(t, sg.port, "DELETE", get_p, "", buf[:])
		testing.expectf(t, s7 == 200, "%s delete: %d", drv, s7)

		s8, _ := test_http_call(t, sg.port, "GET", get_p, "", buf[:])
		testing.expectf(t, s8 == 404, "%s missing after delete: %d", drv, s8)
	}
}

@(test)
test_api_error_codes_and_concurrent_bruteforce :: proc(t: ^testing.T) {
	app: App_State
	ok, msg := app_init(&app, Backend_Config{mock_net = false}, context.allocator)
	testing.expectf(t, ok, "app_init failed: %s", msg)
	if !ok {
		return
	}
	defer app_destroy(&app)

	sg: Server_Group
	started := start_api_server(&sg, &app, 0, 2, context.allocator)
	testing.expect(t, started, "server start")
	if !started {
		return
	}
	defer stop_api_server(&sg, context.allocator)

	buf: [4096]u8
	s503, _ := test_http_call(t, sg.port, "GET", "/api/postgres/items", "", buf[:])
	testing.expect_value(t, s503, u16(503))

	s404, _ := test_http_call(t, sg.port, "GET", "/api/unknown/items", "", buf[:])
	testing.expect_value(t, s404, u16(404))

	s400, _ := test_http_call(t, sg.port, "POST", "/api/sqlite/items", `{"bad":true}`, buf[:])
	testing.expect_value(t, s400, u16(400))

	sum := run_stress(&app, sg.port, 4, 160, context.allocator)
	testing.expect_value(t, sum.err_reqs, 0)
	testing.expect(t, sum.ok_reqs >= 160, "expected >=160 ok stress requests")
}
