#+build linux, darwin
package ono

import "core:os"
import "core:strings"
import "core:testing"
import "onaz:net/loop"
import "onaz:ono/middleware"

// A proxy target can be a Unix socket.

@(test)
test_proxy_forwards_to_unix_socket_target :: proc(t: ^testing.T) {
	path := "build/.tmp/ono-proxy-upstream.sock"
	if err := os.make_directory_all("build/.tmp"); err != nil && err != os.General_Error.Exist {
		testing.expect(t, false, "cannot make build/.tmp")
		return
	}
	_ = os.remove(path)
	target := app_init(Proxy_Target_State, Proxy_Target_State{})
	defer app_destroy(&target)
	get(&target, "/echo", proxy_target_echo)
	trs, terr := start_unix(&target, path, 1)
	if !testing.expect_value(t, terr, loop.Error.None) {
		return
	}
	defer stop(&trs)
	url := strings.concatenate({"unix:", path})
	defer delete(url)
	cfg := middleware.Proxy{targets = []string{url}, strip_prefix = "/api"}
	rig, rok := proxy_rig_start(t, cfg)
	if !rok {
		return
	}
	defer proxy_rig_end(&rig)
	a := test_send(rig.client, "GET", "/api/echo", nil, []Header_Pair{{name = "X-Test", value = "unix"}})
	testing.expect_value(t, a.error, Test_Error.None)
	testing.expect_value(t, a.status, 200)
	body := string(a.body)
	testing.expect(t, strings.has_prefix(body, "GET|/echo|\n"), body)
	testing.expect(t, strings.contains(body, "X-Test: unix\n"), body)
}
