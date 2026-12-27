package ono

import vmem "core:mem/virtual"
import "core:testing"

// The search reads the tables without bounds checks, so tables_check must refuse every table whose
// indexes are out of range. These tests damage one value of a compiled router, expect the check to
// fail, and put the value back.

@(private)
check_router :: proc(t: ^testing.T, r: ^Router) {
	router_init(r)
	purge, _ := router_method_bit(r, "PURGE")
	routes := [?]struct {
		bit:     u8,
		pattern: string,
	}{
		{u8(Router_Method.Get), "/n/:id{[0-9]+}"},
		{u8(Router_Method.Get), "/n/:slug"},
		{u8(Router_Method.Get), "/w/*/card"},
		{u8(Router_Method.Get), "/a/:x?"},
		{purge, "/p"},
		{ALL_BIT, "/p"},
	}
	for route in routes {
		_, err := router_add_bit(r, route.bit, route.pattern)
		testing.expectf(t, err == .None, "add %s: %v", route.pattern, err)
	}
	router_compile(r)
	testing.expect(t, r.compiled, "compile failed")
}

@(test)
test_tables_check_refuses_damaged_rule_tables :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	check_router(t, &r)
	if !r.compiled {
		return
	}
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != .None {
		return
	}
	defer vmem.arena_destroy(&arena)
	scratch := vmem.arena_allocator(&arena)
	tb := &r.tables
	testing.expect(t, tables_check(tb, scratch), "the undamaged tables are refused")
	testing.expect(t, len(tb.rules) == 1 && len(tb.rule_trans) > 0, "the router has no rule table")

	saved_trans := tb.rule_trans[0]
	tb.rule_trans[0] = 0xffff
	testing.expect(t, !tables_check(tb, scratch), "a move out of the table is accepted")
	tb.rule_trans[0] = saved_trans

	saved_start := tb.rules[0].start
	tb.rules[0].start = tb.rules[0].len
	testing.expect(t, !tables_check(tb, scratch), "a start out of the table is accepted")
	tb.rules[0].start = saved_start

	saved_ncls := tb.rules[0].ncls
	tb.rules[0].ncls = 1
	testing.expect(t, !tables_check(tb, scratch), "a wrong class count is accepted")
	tb.rules[0].ncls = saved_ncls

	saved_cls := tb.rule_cls[int('5')]
	tb.rule_cls[int('5')] = 255
	testing.expect(t, !tables_check(tb, scratch), "a class out of range is accepted")
	tb.rule_cls[int('5')] = saved_cls

	saved_rules := tb.rules
	tb.rules = nil
	testing.expect(t, !tables_check(tb, scratch), "a missing rule table is accepted")
	tb.rules = saved_rules
	testing.expect(t, tables_check(tb, scratch), "the tables are not restored")
}

@(test)
test_tables_check_refuses_damaged_edges_and_leaves :: proc(t: ^testing.T) {
	r: Router
	defer router_destroy(&r)
	check_router(t, &r)
	if !r.compiled {
		return
	}
	arena: vmem.Arena
	if vmem.arena_init_growing(&arena) != .None {
		return
	}
	defer vmem.arena_destroy(&arena)
	scratch := vmem.arena_allocator(&arena)
	tb := &r.tables
	special, plain := -1, -1
	for node, i in tb.nodes {
		if node.nparam & NPARAM_RULES != 0 && special < 0 {
			special = i
		}
		if node.nparam != 0 && node.nparam & NPARAM_RULES == 0 && plain < 0 {
			plain = i
		}
	}
	testing.expect(t, special >= 0 && plain >= 0, "the router has no node with a rule or `*` and no node with a plain parameter")
	if special < 0 || plain < 0 {
		return
	}

	first := int(tb.nodes[special].param)
	saved_rule := tb.edge_rules[first]
	tb.edge_rules[first] = u32(len(tb.rules)) // Not a rule, not plain, not a star.
	testing.expect(t, !tables_check(tb, scratch), "an edge with a missing rule is accepted")
	tb.edge_rules[first] = saved_rule

	saved_len := tb.edge_rules
	tb.edge_rules = tb.edge_rules[:len(tb.edge_rules) - 1]
	testing.expect(t, !tables_check(tb, scratch), "a short edge rule table is accepted")
	tb.edge_rules = saved_len

	tb.nodes[special].nparam &= ~NPARAM_RULES // The straight walk would take an edge that needs its rule.
	testing.expect(t, !tables_check(tb, scratch), "a rule edge without its flag is accepted")
	tb.nodes[special].nparam |= NPARAM_RULES

	tb.nodes[plain].nparam |= NPARAM_RULES
	testing.expect(t, !tables_check(tb, scratch), "a flag without a rule edge is accepted")
	tb.nodes[plain].nparam &= ~NPARAM_RULES

	saved_mask := tb.leaves[0].mask
	tb.leaves[0].mask |= u32(1) << 20 // A custom method that the router does not have.
	testing.expect(t, !tables_check(tb, scratch), "a method bit beyond the custom methods is accepted")
	tb.leaves[0].mask = saved_mask

	saved_keys := tb.routes[0].keys
	tb.routes[0].keys = ROUTE_DROPS | u32(len(tb.keys) + 1)
	testing.expect(t, !tables_check(tb, scratch), "a name index out of range is accepted")
	tb.routes[0].keys = saved_keys

	saved_customs := tb.customs
	tb.customs = nil
	testing.expect(t, !tables_check(tb, scratch), "a custom method bit without its name is accepted")
	tb.customs = saved_customs
	testing.expect(t, tables_check(tb, scratch), "the tables are not restored")
}
