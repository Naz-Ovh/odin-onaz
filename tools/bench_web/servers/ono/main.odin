package main

// The ono server of the cross-framework benchmark: the same routes and bodies
// as the Bun, Hono and Go servers in ../ .

import "core:fmt"
import "core:os"
import "core:strconv"
import "onaz:ono"
import "onaz:ono/middleware"

FILE_BYTES :: 64 * 1024
TEXT_CONTENT_TYPE :: "text/plain; charset=utf-8"
JSON_CONTENT_TYPE :: "application/json"
FILE_CONTENT_TYPE :: "application/octet-stream"

// App_State is the whole state of this benchmark server.
App_State :: struct {
	file_body: []u8,
}

// User_View is the answer of GET /user/:id, rendered on every request.
User_View :: struct {
	id:   string,
	name: string,
}

// Json_Body is the request and answer of POST /json.
Json_Body :: struct {
	name: string,
	age:  int,
}

hello :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	return ono.text(200, "Hello, World!")
}

user :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	id := ono.param(c, "id") or_return
	return ono.json(c, 200, User_View{id = id, name = "user"})
}

// json_echo validates the posted object and answers it back.
json_echo :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	v := ono.bind_json(c, Json_Body) or_return
	ono.guard(len(v.name) >= 1 && len(v.name) <= 64 && v.age >= 0 && v.age <= 120, 400, "invalid json") or_return
	return ono.json(c, 200, v)
}

file :: proc(c: ^ono.Ctx(App_State)) -> ono.Res {
	return ono.bytes(200, FILE_CONTENT_TYPE, c.app.file_body)
}

// ws_echo answers every text or binary message with itself.
ws_echo :: proc(ws: ^ono.Ws(App_State), kind: ono.Ws_Kind, data: []u8) {
	switch kind {
	case .Text:
		_ = ono.ws_send(ws, string(data))
	case .Binary:
		_ = ono.ws_send_binary(ws, data)
	}
}

main :: proc() {
	port := 8080
	loops := 1
	for i := 1; i < len(os.args); i += 1 {
		switch os.args[i] {
		case "--port", "--loops":
			if i + 1 >= len(os.args) {
				fmt.eprintln("usage: ono_server --port <n> --loops <n|0=all>")
				os.exit(2)
			}
			value, ok := strconv.parse_int(os.args[i + 1], 10)
			if !ok {
				fmt.eprintln("bad integer:", os.args[i + 1])
				os.exit(2)
			}
			if os.args[i] == "--port" {
				port = value
			} else {
				loops = value
			}
			i += 1
		case:
			fmt.eprintln("usage: ono_server --port <n> --loops <n|0=all>")
			os.exit(2)
		}
	}
	if loops == 0 {
		loops = os.get_processor_core_count()
		if loops < 1 {
			loops = 1
		}
	}
	body := make([]u8, FILE_BYTES)
	for i in 0 ..< len(body) {
		body[i] = u8('a' + i % 26)
	}
	app := ono.app_init(App_State, App_State{file_body = body})
	defer delete(body)
	defer ono.app_destroy(&app)
	ono.get(&app, "/", hello)
	ono.get(&app, "/static", hello)
	ono.get(&app, "/user/:id", user)
	ono.post(&app, "/json", json_echo)
	ono.get(&app, "/file", file)
	ono.get(&app, "/mw", hello, middleware.Request_Id{}, middleware.Cors{}, middleware.Timing{})
	ono.ws(&app, "/ws", ono.Ws_Handlers(App_State){message = ws_echo})
	if problem := ono.app_error(&app); len(problem) > 0 {
		fmt.eprintln("ono setup failed:", problem)
		os.exit(1)
	}
	fmt.printfln("listening 127.0.0.1:%d loops=%d", port, loops)
	if err := ono.listen(&app, "127.0.0.1", port, loops); err != .None {
		fmt.eprintln("ono server ended:", err)
		os.exit(1)
	}
}
