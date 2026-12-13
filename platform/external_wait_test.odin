package platform

import "core:testing"

// Portable table logic behind external waits (external_wait.odin).
// The OS halves are covered by external_linux_test.odin (a real
// pipe fd on epoll) and by the Windows backend's build-time check;
// the slot/id/index mapping tested here is the part both backends
// share, including the object-index mapping Windows' wait result
// needs.
@(test)
test_external_wait_table :: proc(t: ^testing.T) {
	waits: External_Waits
	first_slot, first_id, first_ok := external_wait_add(&waits, 11)
	testing.expect(t, first_ok && first_slot == 0 && first_id != 0, "first registration takes slot 0")
	testing.expect(t, waits.count == 1, "count tracks the first registration")
	_, id_a, ok_a := external_wait_add(&waits, 22)
	_, id_b, ok_b := external_wait_add(&waits, 33)
	testing.expect(t, ok_a && ok_b, "two more registrations accepted")
	testing.expect(t, id_a != id_b && id_a != 0 && id_b != 0, "ids are distinct and nonzero")
	testing.expect(t, waits.count == 3, "count tracks registrations")
	slot, found := external_wait_find(&waits, id_a)
	testing.expect(t, found && slot == 1 && waits.slots[1].token == 22, "find returns the slot and keeps the token")
	_, unknown := external_wait_find(&waits, External_Wait_Id(9999))
	testing.expect(t, !unknown, "unknown id does not match")
	removed, token, removed_ok := external_wait_remove(&waits, id_a)
	testing.expect(t, removed_ok && removed == 1 && token == 22, "remove reports the freed slot and token")
	testing.expect(t, waits.count == 2, "count drops on remove")
	_, still := external_wait_find(&waits, id_a)
	testing.expect(t, !still, "removed id is gone")
	_, _, again := external_wait_remove(&waits, id_a)
	testing.expect(t, !again, "double remove is not ok")
	// The freed slot is reused with a fresh id, so a stale event
	// id never names the newer registration.
	reused, id_c, ok_c := external_wait_add(&waits, 44)
	testing.expect(t, ok_c && reused == 1, "the lowest free slot is reused")
	testing.expect(t, id_c != id_a && waits.slots[1].token == 44, "reused slot gets a new id")
	// Zero id never matches.
	_, zero_ok := external_wait_find(&waits, 0)
	testing.expect(t, !zero_ok, "zero id is not a registration")
}

@(test)
test_external_wait_table_full :: proc(t: ^testing.T) {
	waits: External_Waits
	for i in 0..<EXT_MAX_WAITS {
		_, id, ok := external_wait_add(&waits, u64(i))
		testing.expect(t, ok && id != 0, "registration accepted up to the cap")
	}
	testing.expect(t, waits.count == EXT_MAX_WAITS, "table is full")
	slot, _, full := external_wait_add(&waits, 99)
	testing.expect(t, !full && slot < 0, "a full table is Limit_Reached, not a wrong slot")
}

@(test)
test_external_slot_for_object_index :: proc(t: ^testing.T) {
	waits: External_Waits
	_, id_a, _ := external_wait_add(&waits, 1)
	_, id_b, _ := external_wait_add(&waits, 2)
	_, id_d, _ := external_wait_add(&waits, 4)
	// Windows passes used slots in order, so object index 0 is
	// slot 0, index 1 slot 1, index 2 the slot after the hole.
	slot0, ok0 := external_slot_for_index(&waits, 0)
	slot1, ok1 := external_slot_for_index(&waits, 1)
	slot2, ok2 := external_slot_for_index(&waits, 2)
	testing.expect(t, ok0 && slot0 == 0, "first object maps to slot 0")
	testing.expect(t, ok1 && slot1 == 1, "second object maps to slot 1")
	testing.expect(t, ok2 && slot2 == 2, "third object skips nothing yet")
	_, _, _ = external_wait_remove(&waits, id_b)
	slot_after_hole, ok_hole := external_slot_for_index(&waits, 1)
	testing.expect(t, ok_hole && slot_after_hole == 2, "a hole shifts the remaining objects down")
	_, out_of_range := external_slot_for_index(&waits, 2)
	testing.expect(t, !out_of_range, "an index past the registrations does not match")
	_, negative := external_slot_for_index(&waits, -1)
	testing.expect(t, !negative, "a negative index does not match")
	_ = id_a
	_ = id_d
}