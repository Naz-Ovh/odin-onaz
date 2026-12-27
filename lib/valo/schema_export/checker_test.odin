// Test helper: checks a JSON value against the schema keywords the exporter writes.
// `format` and `default` are notes only. A keyword the checker does not know is reported.
package schema_export

import "core:math"
import "core:unicode/utf8"

Checker :: struct {
	// unknown holds the first keyword the checker does not know.
	unknown: string,
}

// check_schema reports whether the instance passes the schema.
check_schema :: proc(c: ^Checker, schema, inst: Node) -> bool {
	obj, is_obj := schema.(Obj_Node)
	if !is_obj {
		// `true` accepts everything, `false` nothing.
		b, is_bool := schema.(bool)
		return !is_bool || b
	}
	for key, i in obj.keys {
		if !check_keyword(c, obj, key, obj.vals[i], inst) {
			return false
		}
	}
	return true
}

check_keyword :: proc(c: ^Checker, schema: Obj_Node, key: string, val, inst: Node) -> bool {
	switch key {
	case "type":
		return check_type(val, inst)
	case "format", "default":
		return true
	case "properties", "required", "additionalProperties":
		return check_object_keyword(c, schema, key, val, inst)
	case "items", "minItems", "maxItems", "uniqueItems":
		return check_array_keyword(c, key, val, inst)
	case "minLength", "maxLength", "pattern":
		return check_string_keyword(key, val, inst)
	case "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf":
		return check_number_keyword(key, val, inst)
	case "enum":
		items, ok := val.(Arr_Node)
		if !ok {
			return false
		}
		for item in items.items {
			if nodes_equal(item, inst) {
				return true
			}
		}
		return false
	case "const":
		return nodes_equal(val, inst)
	case "allOf":
		items, ok := val.(Arr_Node)
		if !ok {
			return false
		}
		for item in items.items {
			if !check_schema(c, item, inst) {
				return false
			}
		}
		return true
	}
	if len(c.unknown) == 0 {
		c.unknown = key
	}
	return false
}

check_type :: proc(val, inst: Node) -> bool {
	if name, ok := val.(string); ok {
		return has_type(name, inst)
	}
	names, ok := val.(Arr_Node)
	if !ok {
		return false
	}
	for item in names.items {
		if name, is_str := item.(string); is_str && has_type(name, inst) {
			return true
		}
	}
	return false
}

has_type :: proc(name: string, inst: Node) -> bool {
	switch name {
	case "string":
		_, ok := inst.(string)
		return ok
	case "boolean":
		_, ok := inst.(bool)
		return ok
	case "null":
		_, ok := inst.(Null_Node)
		return ok
	case "array":
		_, ok := inst.(Arr_Node)
		return ok
	case "object":
		_, ok := inst.(Obj_Node)
		return ok
	case "number":
		_, ok := inst.(Num_Node)
		return ok
	case "integer":
		n, ok := inst.(Num_Node)
		return ok && (n.is_int || (math.floor(n.f) == n.f))
	}
	return false
}

check_object_keyword :: proc(c: ^Checker, schema: Obj_Node, key: string, val, inst: Node) -> bool {
	obj, is_obj := inst.(Obj_Node)
	if !is_obj {
		return true
	}
	switch key {
	case "properties":
		props, ok := val.(Obj_Node)
		if !ok {
			return false
		}
		for name, i in props.keys {
			if sub, has := obj_get(obj, name); has && !check_schema(c, props.vals[i], sub) {
				return false
			}
		}
	case "required":
		names, ok := val.(Arr_Node)
		if !ok {
			return false
		}
		for item in names.items {
			name, is_str := item.(string)
			if _, has := obj_get(obj, name); !is_str || !has {
				return false
			}
		}
	case "additionalProperties":
		// Only `false` is written: no name outside `properties` may appear.
		props, _ := obj_get(schema, "properties")
		known, _ := props.(Obj_Node)
		if b, is_bool := val.(bool); is_bool && !b {
			for name in obj.keys {
				if _, found := obj_get(known, name); !found {
					return false
				}
			}
		}
	}
	return true
}

check_array_keyword :: proc(c: ^Checker, key: string, val, inst: Node) -> bool {
	arr, is_arr := inst.(Arr_Node)
	if !is_arr {
		return true
	}
	switch key {
	case "items":
		for item in arr.items {
			if !check_schema(c, val, item) {
				return false
			}
		}
	case "minItems":
		return i128(len(arr.items)) >= num_of(val).i
	case "maxItems":
		return i128(len(arr.items)) <= num_of(val).i
	case "uniqueItems":
		if b, ok := val.(bool); ok && b {
			for a in 0 ..< len(arr.items) {
				for b in a + 1 ..< len(arr.items) {
					if nodes_equal(arr.items[a], arr.items[b]) {
						return false
					}
				}
			}
		}
	}
	return true
}

check_string_keyword :: proc(key: string, val, inst: Node) -> bool {
	text, is_str := inst.(string)
	if !is_str {
		return true
	}
	switch key {
	case "minLength":
		return i128(utf8.rune_count_in_string(text)) >= num_of(val).i
	case "maxLength":
		return i128(utf8.rune_count_in_string(text)) <= num_of(val).i
	case "pattern":
		pattern, ok := val.(string)
		if !ok {
			return false
		}
		prog, compiled := re_compile(pattern)
		return compiled && re_search(prog, text)
	}
	return true
}

check_number_keyword :: proc(key: string, val, inst: Node) -> bool {
	n, is_num := inst.(Num_Node)
	if !is_num {
		return true
	}
	limit := num_of(val)
	switch key {
	case "minimum":
		return num_cmp(n, limit) >= 0
	case "maximum":
		return num_cmp(n, limit) <= 0
	case "exclusiveMinimum":
		return num_cmp(n, limit) > 0
	case "exclusiveMaximum":
		return num_cmp(n, limit) < 0
	case "multipleOf":
		if n.is_int && limit.is_int {
			return limit.i != 0 && n.i % limit.i == 0
		}
		return limit.f != 0 && math.mod(n.f, limit.f) == 0
	}
	return true
}

num_of :: proc(n: Node) -> Num_Node {
	num, _ := n.(Num_Node)
	return num
}

// num_cmp orders two numbers; integers are compared exactly.
num_cmp :: proc(a, b: Num_Node) -> int {
	if a.is_int && b.is_int {
		return -1 if a.i < b.i else (1 if a.i > b.i else 0)
	}
	return -1 if a.f < b.f else (1 if a.f > b.f else 0)
}

// nodes_equal compares two JSON values as JSON Schema does.
nodes_equal :: proc(a, b: Node) -> bool {
	switch x in a {
	case Null_Node:
		_, ok := b.(Null_Node)
		return ok
	case bool:
		y, ok := b.(bool)
		return ok && x == y
	case Num_Node:
		y, ok := b.(Num_Node)
		return ok && num_cmp(x, y) == 0
	case string:
		y, ok := b.(string)
		return ok && x == y
	case Arr_Node:
		y, ok := b.(Arr_Node)
		if !ok || len(x.items) != len(y.items) {
			return false
		}
		for item, i in x.items {
			if !nodes_equal(item, y.items[i]) {
				return false
			}
		}
		return true
	case Obj_Node:
		y, ok := b.(Obj_Node)
		if !ok || len(x.keys) != len(y.keys) {
			return false
		}
		for key, i in x.keys {
			other, has := obj_get(y, key)
			if !has || !nodes_equal(x.vals[i], other) {
				return false
			}
		}
		return true
	}
	return false
}
