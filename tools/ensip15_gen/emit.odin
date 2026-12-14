// Emission of chain/evm/ens/ensip15_tables_generated.odin from the parsed
// ENSIP-15 spec. Code point sets are emitted as sorted [lo, hi] range
// pairs, identical group sets are emitted once and referenced by every
// group that uses them, and the emoji matcher is emitted as a flat trie
// over all FE0F-optional variants of the spec emoji sequences.
package main

import "core:fmt"
import "core:slice"
import "core:strings"

VALUES_PER_LINE :: 128

Trie_Node :: struct {
	child_cp:  [dynamic]rune,
	child_idx: [dynamic]int,
	term:      int,
}

Emoji_Tables :: struct {
	edge_cp:    []rune,
	edge_child: []u32,
	node_first: []u32,
	node_term:  []i32,
	canon_pool: []rune,
	canon_off:  []u32,
}

Group_Sets :: struct {
	sets:        [][]u32,
	primary_idx: []int,
	secondary_idx: []int,
}

ranges_from_sorted :: proc(values: []u32) -> []u32 {
	if len(values) == 0 {
		return make([]u32, 0)
	}
	out := make([dynamic]u32, 0, len(values))
	lo := values[0]
	prev := values[0]
	for cp in values[1:] {
		if cp == prev + 1 {
			prev = cp
			continue
		}
		append(&out, lo, prev)
		lo = cp
		prev = cp
	}
	append(&out, lo, prev)
	return out[:]
}

ranges_from_bool :: proc(flags: []bool) -> []u32 {
	out := make([dynamic]u32, 0, 1024)
	in_run := false
	lo: u32
	for cp, i in flags {
		if cp && !in_run {
			lo = u32(i)
			in_run = true
		} else if !cp && in_run {
			append(&out, lo, u32(i - 1))
			in_run = false
		}
	}
	if in_run {
		append(&out, lo, u32(len(flags) - 1))
	}
	return out[:]
}

set_key :: proc(ranges: []u32) -> string {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for value in ranges {
		fmt.sbprintf(&b, "%d,", value)
	}
	cloned, _ := strings.clone(strings.to_string(b), context.allocator)
	return cloned
}

build_group_sets :: proc(spec: ^Spec_Data) -> Group_Sets {
	sets := make([dynamic][]u32, 0, 176)
	seen := make(map[string]int)
	defer delete(seen)
	primary_idx := make([]int, len(spec.groups))
	secondary_idx := make([]int, len(spec.groups))
	get_idx :: proc(sets: ^[dynamic][]u32, seen: ^map[string]int, ranges: []u32) -> int {
		key := set_key(ranges)
		defer delete(key)
		if idx, ok := seen^[key]; ok {
			delete(ranges)
			return idx
		}
		idx := len(sets^)
		append(sets, ranges)
		cloned_key, _ := strings.clone(key, context.allocator)
		seen^[cloned_key] = idx
		return idx
	}
	for group, i in spec.groups {
		primary_idx[i] = get_idx(&sets, &seen, ranges_from_sorted(group.primary))
		secondary_idx[i] = get_idx(&sets, &seen, ranges_from_sorted(group.secondary))
	}
	return Group_Sets{sets = sets[:], primary_idx = primary_idx, secondary_idx = secondary_idx}
}

trie_insert :: proc(nodes: ^[dynamic]Trie_Node, variant: []rune, canon_idx: int) {
	node := 0
	for cp in variant {
		found := -1
		for child_cp, i in nodes[node].child_cp {
			if child_cp == cp {
				found = nodes[node].child_idx[i]
				break
			}
		}
		if found < 0 {
			found = len(nodes^)
			append(&nodes[node].child_cp, cp)
			append(&nodes[node].child_idx, found)
			append(nodes, Trie_Node{term = -1})
		}
		node = found
	}
	if nodes[node].term >= 0 {
		fail("duplicate emoji variant ending at code points %v", variant)
	}
	nodes[node].term = canon_idx
}

sort_trie_children :: proc(nodes: []Trie_Node) {
	for i in 0 ..< len(nodes) {
		cps := nodes[i].child_cp[:]
		idxs := nodes[i].child_idx[:]
		for j in 1 ..< len(cps) {
			for k := j; k > 0 && cps[k - 1] > cps[k]; k -= 1 {
				cps[k - 1], cps[k] = cps[k], cps[k - 1]
				idxs[k - 1], idxs[k] = idxs[k], idxs[k - 1]
			}
		}
	}
}

build_emoji_tables :: proc(spec: ^Spec_Data) -> Emoji_Tables {
	nodes := make([dynamic]Trie_Node, 0, 8192)
	defer {
		for i in 0 ..< len(nodes) {
			delete(nodes[i].child_cp)
			delete(nodes[i].child_idx)
		}
		delete(nodes)
	}
	append(&nodes, Trie_Node{term = -1})
	variant := make([dynamic]rune, 0, 16)
	defer delete(variant)
	for seq, canon_idx in spec.emoji {
		fe_count := 0
		for cp in seq {
			if cp == FE0F {
				fe_count += 1
			}
		}
		if fe_count > 20 {
			fail("emoji sequence %d has %d FE0F variation selectors, too many to expand", canon_idx, fe_count)
		}
		for mask in 0 ..< (1 << uint(fe_count)) {
			clear(&variant)
			fe_seen := 0
			for cp in seq {
				if cp == FE0F {
					include := (mask >> uint(fe_seen)) & 1 == 1
					fe_seen += 1
					if !include {
						continue
					}
				}
				append(&variant, cp)
			}
			trie_insert(&nodes, variant[:], canon_idx)
		}
	}
	sort_trie_children(nodes[:])

	tables: Emoji_Tables
	tables.node_first = make([]u32, len(nodes) + 1)
	tables.node_term = make([]i32, len(nodes))
	edge_cp := make([dynamic]rune, 0, len(nodes))
	edge_child := make([dynamic]u32, 0, len(nodes))
	for node, i in nodes {
		tables.node_first[i] = u32(len(edge_cp))
		tables.node_term[i] = i32(node.term)
		for edge, j in node.child_cp {
			append(&edge_cp, edge)
			append(&edge_child, u32(node.child_idx[j]))
		}
	}
	tables.node_first[len(nodes)] = u32(len(edge_cp))
	tables.edge_cp = edge_cp[:]
	tables.edge_child = edge_child[:]

	canon_pool := make([dynamic]rune, 0, 14000)
	tables.canon_off = make([]u32, len(spec.emoji) + 1)
	for seq, i in spec.emoji {
		tables.canon_off[i] = u32(len(canon_pool))
		append(&canon_pool, ..seq)
	}
	tables.canon_off[len(spec.emoji)] = u32(len(canon_pool))
	tables.canon_pool = canon_pool[:]
	return tables
}

emit_u32_array :: proc(b: ^strings.Builder, name: string, values: []u32) {
	strings.write_string(b, "@(rodata)\n")
	strings.write_string(b, name)
	strings.write_string(b, " := [?]u32{\n")
	for value, i in values {
		if i % VALUES_PER_LINE == 0 {
			strings.write_string(b, "\t")
		}
		fmt.sbprintf(b, "%d,", value)
		if i % VALUES_PER_LINE == VALUES_PER_LINE - 1 {
			strings.write_string(b, "\n")
		} else {
			strings.write_string(b, " ")
		}
	}
	if len(values) % VALUES_PER_LINE != 0 {
		strings.write_string(b, "\n")
	}
	strings.write_string(b, "}\n\n")
}

emit_rune_array :: proc(b: ^strings.Builder, name: string, values: []rune) {
	strings.write_string(b, "@(rodata)\n")
	strings.write_string(b, name)
	strings.write_string(b, " := [?]rune{\n")
	for value, i in values {
		if i % VALUES_PER_LINE == 0 {
			strings.write_string(b, "\t")
		}
		fmt.sbprintf(b, "%d,", value)
		if i % VALUES_PER_LINE == VALUES_PER_LINE - 1 {
			strings.write_string(b, "\n")
		} else {
			strings.write_string(b, " ")
		}
	}
	if len(values) % VALUES_PER_LINE != 0 {
		strings.write_string(b, "\n")
	}
	strings.write_string(b, "}\n\n")
}

emit_i32_array :: proc(b: ^strings.Builder, name: string, values: []i32) {
	strings.write_string(b, "@(rodata)\n")
	strings.write_string(b, name)
	strings.write_string(b, " := [?]i32{\n")
	for value, i in values {
		if i % VALUES_PER_LINE == 0 {
			strings.write_string(b, "\t")
		}
		fmt.sbprintf(b, "%d,", value)
		if i % VALUES_PER_LINE == VALUES_PER_LINE - 1 {
			strings.write_string(b, "\n")
		} else {
			strings.write_string(b, " ")
		}
	}
	if len(values) % VALUES_PER_LINE != 0 {
		strings.write_string(b, "\n")
	}
	strings.write_string(b, "}\n\n")
}

emit_u16_array :: proc(b: ^strings.Builder, name: string, values: []u16) {
	strings.write_string(b, "@(rodata)\n")
	strings.write_string(b, name)
	strings.write_string(b, " := [?]u16{\n")
	for value, i in values {
		if i % VALUES_PER_LINE == 0 {
			strings.write_string(b, "\t")
		}
		fmt.sbprintf(b, "%d,", value)
		if i % VALUES_PER_LINE == VALUES_PER_LINE - 1 {
			strings.write_string(b, "\n")
		} else {
			strings.write_string(b, " ")
		}
	}
	if len(values) % VALUES_PER_LINE != 0 {
		strings.write_string(b, "\n")
	}
	strings.write_string(b, "}\n\n")
}

emit_header :: proc(b: ^strings.Builder, spec: ^Spec_Data) {
	metadata := [?]string{spec.created, spec.unicode, spec.cldr}
	for s in metadata {
		if strings.contains_any(s, "\"\\") {
			fail("spec metadata string %q cannot be emitted safely", s)
		}
	}
	fmt.sbprintf(
		b,
		`// DO NOT EDIT. Generated by tools/ensip15_gen from the official
// ENSIP-15 spec.json of adraffy/ens-normalize.js at commit %s
// (spec created %s, Unicode %s, CLDR %s). Regenerate with:
//   odin run tools/ensip15_gen -collection:onaz=. -- --download
//
// The spec Unicode version matches onaz:text/unicode_norm, so NFC/NFD
// are reused from that package instead of the spec nf.json tables.
//
// Code point sets are sorted [lo, hi] range pairs. Emoji sequences are
// stored fully expanded over FE0F-optional variants in a flat trie;
// terminal nodes index the canonical sequences in ENSIP15_EMOJI_CANON.
package ens

ENSIP15_SPEC_COMMIT :: "%s"
ENSIP15_SPEC_CREATED :: "%s"
ENSIP15_SPEC_UNICODE :: "%s"
ENSIP15_SPEC_CLDR :: "%s"
ENSIP15_NSM_MAX :: %d
ENSIP15_GROUP_COUNT :: %d

`,
		PINNED_COMMIT, spec.created, spec.unicode, spec.cldr,
		PINNED_COMMIT, spec.created, spec.unicode, spec.cldr, spec.nsm_max, len(spec.groups),
	)
}

emit_bool_array :: proc(b: ^strings.Builder, name: string, values: []bool) {
	strings.write_string(b, "@(rodata)\n")
	strings.write_string(b, name)
	strings.write_string(b, " := [?]bool{\n")
	for value, i in values {
		if i % VALUES_PER_LINE == 0 {
			strings.write_string(b, "\t")
		}
		if value {
			strings.write_string(b, "true,")
		} else {
			strings.write_string(b, "false,")
		}
		if i % VALUES_PER_LINE == VALUES_PER_LINE - 1 {
			strings.write_string(b, "\n")
		} else {
			strings.write_string(b, " ")
		}
	}
	if len(values) % VALUES_PER_LINE != 0 {
		strings.write_string(b, "\n")
	}
	strings.write_string(b, "}\n\n")
}

emit_groups :: proc(b: ^strings.Builder, spec: ^Spec_Data, sets: Group_Sets) {
	pool := make([dynamic]u32, 0, 4096)
	off := make([]u32, len(sets.sets) + 1)
	for set_ranges, i in sets.sets {
		off[i] = u32(len(pool))
		append(&pool, ..set_ranges)
	}
	off[len(sets.sets)] = u32(len(pool))
	emit_u32_array(b, "ENSIP15_GROUP_SET_POOL", pool[:])
	emit_u32_array(b, "ENSIP15_GROUP_SET_OFF", off)
	delete(pool)
	delete(off)

	primary := make([]u16, len(spec.groups))
	secondary := make([]u16, len(spec.groups))
	names := make([]string, len(spec.groups))
	check_nsm := make([]bool, len(spec.groups))
	restricted := make([]bool, len(spec.groups))
	for group, i in spec.groups {
		primary[i] = u16(sets.primary_idx[i])
		secondary[i] = u16(sets.secondary_idx[i])
		names[i] = group.name
		check_nsm[i] = group.check_nsm
		restricted[i] = group.restricted
	}
	emit_u16_array(b, "ENSIP15_GROUP_PRIMARY_SET", primary)
	emit_u16_array(b, "ENSIP15_GROUP_SECONDARY_SET", secondary)
	emit_bool_array(b, "ENSIP15_GROUP_CHECK_NSM", check_nsm)
	emit_bool_array(b, "ENSIP15_GROUP_RESTRICTED", restricted)
	strings.write_string(b, "@(rodata)\nENSIP15_GROUP_NAME := [?]string{\n")
	for name, i in names {
		if i % 8 == 0 {
			strings.write_string(b, "\t")
		}
		strings.write_string(b, "\"")
		strings.write_string(b, name)
		strings.write_string(b, "\",")
		if i % 8 == 7 {
			strings.write_string(b, "\n")
		} else {
			strings.write_string(b, " ")
		}
	}
	strings.write_string(b, "\n}\n\n")
	delete(primary)
	delete(secondary)
	delete(names)
	delete(check_nsm)
	delete(restricted)
}

emit_mapped :: proc(b: ^strings.Builder, spec: ^Spec_Data) {
	srcs := make([]rune, len(spec.mapped))
	pool := make([dynamic]rune, 0, 8192)
	off := make([]u32, len(spec.mapped) + 1)
	for entry, i in spec.mapped {
		srcs[i] = entry.src
		off[i] = u32(len(pool))
		append(&pool, ..entry.targets)
	}
	off[len(spec.mapped)] = u32(len(pool))
	emit_rune_array(b, "ENSIP15_MAPPED_SRC", srcs)
	emit_rune_array(b, "ENSIP15_MAPPED_POOL", pool[:])
	emit_u32_array(b, "ENSIP15_MAPPED_OFF", off)
	delete(srcs)
	delete(pool)
	delete(off)
}

emit_wholes :: proc(b: ^strings.Builder, spec: ^Spec_Data) {
	pool := make([dynamic]rune, 0, 2048)
	off := make([]u32, len(spec.wholes) + 1)
	confused := make([dynamic]Confused_Entry, 0, 2048)
	valid_all := make([dynamic]u32, 0, 256)
	for whole, i in spec.wholes {
		off[i] = u32(len(pool))
		for cp in whole.valid {
			append(&pool, rune(cp))
			append(&valid_all, cp)
		}
		for cp in whole.confused {
			append(&pool, rune(cp))
			append(&confused, Confused_Entry{cp = rune(cp), whole = i})
		}
	}
	off[len(spec.wholes)] = u32(len(pool))
	slice.sort_by(confused[:], confused_less)
	for i in 1 ..< len(confused) {
		if confused[i].cp == confused[i - 1].cp {
			fail("code point %d is confused in more than one whole", confused[i].cp)
		}
	}
	confused_cps := make([]rune, len(confused))
	confused_idx := make([]u16, len(confused))
	for entry, i in confused {
		confused_cps[i] = entry.cp
		confused_idx[i] = u16(entry.whole)
	}
	slice.sort(valid_all[:])
	check_strictly_increasing(valid_all[:], "whole valid set")
	emit_rune_array(b, "ENSIP15_WHOLE_POOL", pool[:])
	emit_u32_array(b, "ENSIP15_WHOLE_OFF", off)
	emit_rune_array(b, "ENSIP15_WHOLE_CONFUSED", confused_cps)
	emit_u16_array(b, "ENSIP15_WHOLE_CONFUSED_WHOLE", confused_idx)
	emit_u32_array(b, "ENSIP15_WHOLE_VALID_RANGES", ranges_from_sorted(valid_all[:]))
	delete(pool)
	delete(off)
	delete(confused)
	delete(valid_all)
	delete(confused_cps)
	delete(confused_idx)
}

emit_generated :: proc(spec: ^Spec_Data) -> string {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	emit_header(&b, spec)

	valid_ranges := ranges_from_bool(spec.valid)
	defer delete(valid_ranges)
	emit_u32_array(&b, "ENSIP15_VALID_RANGES", valid_ranges)
	emit_u32_array(&b, "ENSIP15_CM_RANGES", ranges_from_sorted(spec.cm))
	emit_u32_array(&b, "ENSIP15_NSM_RANGES", ranges_from_sorted(spec.nsm))
	emit_u32_array(&b, "ENSIP15_IGNORED_RANGES", ranges_from_sorted(spec.ignored))

	fenced_runes := make([]rune, len(spec.fenced))
	for cp, i in spec.fenced {
		fenced_runes[i] = rune(cp)
	}
	emit_rune_array(&b, "ENSIP15_FENCED", fenced_runes)
	delete(fenced_runes)

	sets := build_group_sets(spec)
	emit_groups(&b, spec, sets)
	emit_mapped(&b, spec)
	emit_wholes(&b, spec)

	emoji := build_emoji_tables(spec)
	emit_rune_array(&b, "ENSIP15_EMOJI_EDGE_CP", emoji.edge_cp)
	emit_u32_array(&b, "ENSIP15_EMOJI_EDGE_CHILD", emoji.edge_child)
	emit_u32_array(&b, "ENSIP15_EMOJI_NODE_FIRST", emoji.node_first)
	emit_i32_array(&b, "ENSIP15_EMOJI_NODE_TERM", emoji.node_term)
	emit_rune_array(&b, "ENSIP15_EMOJI_CANON_POOL", emoji.canon_pool)
	emit_u32_array(&b, "ENSIP15_EMOJI_CANON_OFF", emoji.canon_off)

	return strings.clone(strings.to_string(b), context.allocator)
}
