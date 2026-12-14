package main

import "core:fmt"
import "core:strings"
import "onaz:net/jsonrpc"

main :: proc() {
	entries := []jsonrpc.Mock_Entry{
		{method = "greet", params = `["world"]`, response = `{"jsonrpc":"2.0","id":0,"result":"hello"}`},
	}
	client := jsonrpc.client_init(jsonrpc.Mock_Transport{entries = entries})
	defer jsonrpc.client_destroy(&client)
	result, err := jsonrpc.call(&client, "greet", `["world"]`)
	if err != nil {
		fmt.eprintln("call failed")
		jsonrpc.error_destroy(&err)
		return
	}
	fmt.println("call:", result)
	delete(result)

	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)
	jsonrpc.batch_begin(&builder)
	jsonrpc.request_begin(&builder, 2, "greet")
	jsonrpc.param_string(&builder, "world")
	jsonrpc.request_end(&builder)
	jsonrpc.request_begin(&builder, 3, "greet")
	jsonrpc.param_string(&builder, "world")
	jsonrpc.request_end(&builder)
	jsonrpc.batch_end(&builder)
	responses, batch_err := jsonrpc.call_batch(&client, builder.buf[:])
	if batch_err != nil {
		fmt.eprintln("batch failed")
		jsonrpc.error_destroy(&batch_err)
		return
	}
	defer jsonrpc.batch_responses_destroy(&responses)
	ids := []u64{2, 3}
	for id in ids {
		if response, ok := jsonrpc.batch_response_find(responses, id); ok {
			fmt.println("batch:", id, response.result)
		}
	}
}
