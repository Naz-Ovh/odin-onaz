package main

// Maps the parsed JSON trees onto the Wycheproof document shapes.

ecdsa_doc_from_json :: proc(root: ^Json_Node) -> (doc: Ecdsa_File_Json, ok: bool) {
	if root == nil || root.kind != .Object {
		return {}, false
	}
	doc.algorithm = json_string(root, "algorithm")
	groups := json_field(root, "testGroups")
	if groups == nil || groups.kind != .Array {
		return {}, false
	}
	doc.test_groups = make([]Ecdsa_Group_Json, len(groups.array))
	for group_node, gi in groups.array {
		if group_node.kind != .Object {
			return {}, false
		}
		group: Ecdsa_Group_Json
		group.type = json_string(group_node, "type")
		group.sha = json_string(group_node, "sha")
		key_node := json_field(group_node, "publicKey")
		if key_node == nil || key_node.kind != .Object {
			return {}, false
		}
		group.public_key.curve = json_string(key_node, "curve")
		group.public_key.uncompressed = json_string(key_node, "uncompressed")
		tests := json_field(group_node, "tests")
		if tests == nil || tests.kind != .Array {
			return {}, false
		}
		group.tests = make([]Ecdsa_Test_Json, len(tests.array))
		for test_node, ti in tests.array {
			if test_node.kind != .Object {
				return {}, false
			}
			test: Ecdsa_Test_Json
			test.tc_id = json_int(test_node, "tcId")
			test.comment = json_string(test_node, "comment")
			test.msg = json_string(test_node, "msg")
			test.sig = json_string(test_node, "sig")
			test.result = json_string(test_node, "result")
			group.tests[ti] = test
		}
		doc.test_groups[gi] = group
	}
	return doc, true
}

ecdsa_doc_destroy :: proc(doc: ^Ecdsa_File_Json) {
	for &group in doc.test_groups {
		delete(group.tests)
	}
	delete(doc.test_groups)
}

ecdh_doc_from_json :: proc(root: ^Json_Node) -> (doc: Ecdh_File_Json, ok: bool) {
	if root == nil || root.kind != .Object {
		return {}, false
	}
	doc.algorithm = json_string(root, "algorithm")
	groups := json_field(root, "testGroups")
	if groups == nil || groups.kind != .Array {
		return {}, false
	}
	doc.test_groups = make([]Ecdh_Group_Json, len(groups.array))
	for group_node, gi in groups.array {
		if group_node.kind != .Object {
			return {}, false
		}
		group: Ecdh_Group_Json
		group.type = json_string(group_node, "type")
		group.curve = json_string(group_node, "curve")
		group.encoding = json_string(group_node, "encoding")
		tests := json_field(group_node, "tests")
		if tests == nil || tests.kind != .Array {
			return {}, false
		}
		group.tests = make([]Ecdh_Test_Json, len(tests.array))
		for test_node, ti in tests.array {
			if test_node.kind != .Object {
				return {}, false
			}
			test: Ecdh_Test_Json
			test.tc_id = json_int(test_node, "tcId")
			test.comment = json_string(test_node, "comment")
			test.public = json_string(test_node, "public")
			test.private = json_string(test_node, "private")
			test.shared = json_string(test_node, "shared")
			test.result = json_string(test_node, "result")
			group.tests[ti] = test
		}
		doc.test_groups[gi] = group
	}
	return doc, true
}

ecdh_doc_destroy :: proc(doc: ^Ecdh_File_Json) {
	for &group in doc.test_groups {
		delete(group.tests)
	}
	delete(doc.test_groups)
}
