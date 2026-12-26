package main

// Direct event-log and custom-error decoders using shared decode helpers.

@(private)
emit_event_data_fields :: proc(g: ^Generator, ev: G_Event, cleanup: string) {
	for j in 0 ..< len(ev.fields) {
		if ev.ev.inputs[j].indexed {
			continue
		}
		field := ev.fields[j]
		node := g.decs[ev.input_dec[j]]
		emit(g, "\t{")
		if node.is_dyn {
			emit(g, "\t\tr := abi.word_reader_at(log_data, 0, cursor)")
			emit(g, "\t\ttarget, oerr := abi.word_reader_offset(&r, head_end)")
			emit(g, "\t\tif oerr != .None {")
			emit_dec_cleanup_return(g, "\t\t\t", "{}", "oerr", cleanup)
			emit(g, "\t\t}")
			emitf(g, "\t\titem, derr := %s(log_data, target, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		} else {
			emitf(g, "\t\titem, derr := %s(log_data, cursor, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		}
		emit(g, "\t\tif derr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "{}", "derr", cleanup)
		emit(g, "\t\t}")
		emitf(g, "\t\tout.%s = item", field.name)
		emit(g, "\t}")
		if node.is_dyn {
			emit(g, "\tcursor += 32")
		} else if node.head_words > 0 {
			emitf(g, "\tcursor += %d", node.head_words * 32)
		}
	}
}

@(private)
emit_event_topic_fields :: proc(g: ^Generator, ev: G_Event, cleanup: string) {
	topic_idx := 0
	if !ev.ev.anonymous {
		topic_idx = 1
	}
	for j in 0 ..< len(ev.fields) {
		if !ev.ev.inputs[j].indexed {
			continue
		}
		field := ev.fields[j]
		if ev.input_dec[j] < 0 {
			emitf(g, "\tout.%s = log_topics[%d]", field.name, topic_idx)
		} else {
			emit(g, "\t{")
			emit(g, "\t\tbudget_values = 0")
			emit(g, "\t\tbudget_zero = 0")
			emitf(g, "\t\ttopic_word := log_topics[%d]", topic_idx)
			emitf(g, "\t\titem, derr := %s(topic_word[:], 0, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", ev.input_dec[j]))
			emit(g, "\t\tif derr != .None {")
			emit_dec_cleanup_return(g, "\t\t\t", "{}", "derr", cleanup)
			emit(g, "\t\t}")
			emitf(g, "\t\tout.%s = item", field.name)
			emit(g, "\t}")
		}
		topic_idx += 1
	}
}

@(private)
emit_event_decode :: proc(g: ^Generator, ev: G_Event) {
	emit(g, "@(require_results)")
	emitf(g, "%s :: proc(log_topics: []types.Hash, log_data: []u8, allocator := context.allocator) -> (%s, abi.Error) {", ev.proc_name, ev.struct_name)
	indexed_count := 0
	for input in ev.ev.inputs {
		if input.indexed {
			indexed_count += 1
		}
	}
	expected_topics := indexed_count
	if !ev.ev.anonymous {
		expected_topics += 1
	}
	emitf(g, "\tif len(log_topics) != %d {", expected_topics)
	emit(g, "\t\treturn {}, abi.Error.Topic_Count_Mismatch")
	emit(g, "\t}")
	if !ev.ev.anonymous {
		emitf(g, "\tif log_topics[0] != %s {", ev.topic_con)
		emit(g, "\t\treturn {}, abi.Error.Selector_Mismatch")
		emit(g, "\t}")
	}
	nonidx_count := 0
	head_words := 0
	has_dyn_nonidx := false
	need_budget := false
	for j in 0 ..< len(ev.fields) {
		if !ev.ev.inputs[j].indexed {
			nonidx_count += 1
			node := g.decs[ev.input_dec[j]]
			head_words += node.head_words
			if node.is_dyn {
				has_dyn_nonidx = true
			}
			need_budget = true
		} else if ev.input_dec[j] >= 0 {
			need_budget = true
		}
	}
	emitf(g, "\tout: %s", ev.struct_name)
	if need_budget {
		emit(g, "\tbudget_values := 0")
		emit(g, "\tbudget_zero := 0")
	}
	cleanup := helper_name(g, "destroy", ev.struct_desc)
	if nonidx_count > 0 {
		head_bytes := head_words * 32
		if head_bytes > 0 {
			emitf(g, "\tif %d > len(log_data) {", head_bytes)
			emit(g, "\t\treturn {}, abi.Error.Input_Too_Short")
			emit(g, "\t}")
		}
		emit(g, "\tcursor := 0")
		if has_dyn_nonidx {
			emitf(g, "\thead_end := %d", head_bytes)
		}
		emit_event_data_fields(g, ev, cleanup)
	}
	emit_event_topic_fields(g, ev, cleanup)
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "")
}

@(private)
emit_error_decode :: proc(g: ^Generator, er: G_Error) {
	emit(g, "@(require_results)")
	emitf(g, "%s :: proc(data: []u8, allocator := context.allocator) -> (%s, abi.Error) {", er.proc_name, er.struct_name)
	emit(g, "\tif len(data) < 4 {")
	emit(g, "\t\treturn {}, .Input_Too_Short")
	emit(g, "\t}")
	emit(g, "\tactual: [4]u8")
	emit(g, "\tcopy(actual[:], data[:4])")
	emitf(g, "\tif actual != %s {", er.selector_con)
	emit(g, "\t\treturn {}, .Selector_Mismatch")
	emit(g, "\t}")
	if len(er.fields) == 0 {
		emit(g, "\treturn {}, .None")
		emit(g, "}")
		emit(g, "")
		return
	}
	head_words := 0
	has_dyn := false
	for dec_id in er.input_dec {
		node := g.decs[dec_id]
		head_words += node.head_words
		if node.is_dyn {
			has_dyn = true
		}
	}
	head_bytes := head_words * 32
	emitf(g, "\tout: %s", er.struct_name)
	emit(g, "\tpayload := data[4:]")
	if head_bytes > 0 {
		emitf(g, "\tif %d > len(payload) {", head_bytes)
		emit(g, "\t\treturn {}, abi.Error.Input_Too_Short")
		emit(g, "\t}")
	}
	emit(g, "\tbudget_values := 0")
	emit(g, "\tbudget_zero := 0")
	emit(g, "\tcursor := 0")
	if has_dyn {
		emitf(g, "\thead_end := %d", head_bytes)
	}
	cleanup := helper_name(g, "destroy", er.struct_desc)
	for j in 0 ..< len(er.fields) {
		field := er.fields[j]
		node := g.decs[er.input_dec[j]]
		emit(g, "\t{")
		if node.is_dyn {
			emit(g, "\t\tr := abi.word_reader_at(payload, 0, cursor)")
			emit(g, "\t\ttarget, oerr := abi.word_reader_offset(&r, head_end)")
			emit(g, "\t\tif oerr != .None {")
			emit_dec_cleanup_return(g, "\t\t\t", "{}", "oerr", cleanup)
			emit(g, "\t\t}")
			emitf(g, "\t\titem, derr := %s(payload, target, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		} else {
			emitf(g, "\t\titem, derr := %s(payload, cursor, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		}
		emit(g, "\t\tif derr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "{}", "derr", cleanup)
		emit(g, "\t\t}")
		emitf(g, "\t\tout.%s = item", field.name)
		emit(g, "\t}")
		if node.is_dyn {
			emit(g, "\tcursor += 32")
		} else if node.head_words > 0 {
			emitf(g, "\tcursor += %d", node.head_words * 32)
		}
	}
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "")
}
