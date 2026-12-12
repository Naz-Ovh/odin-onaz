package dht

import "core:testing"
import "core:time"

at_secs :: proc(seconds: int) -> time.Tick {
	return time.tick_add(time.Tick{}, time.Duration(seconds) * time.Second)
}

routing_contact :: proc(first: u8, last: u8) -> Contact {
	id: Node_Id
	id[0] = first
	id[19] = last
	return Contact{id = id, addr = make_address(192, 0, 2, last, 6000)}
}

@(test)
test_xor_distance_and_bucket_index :: proc(t: ^testing.T) {
	a := routing_contact(0, 0).id
	b := routing_contact(0, 0).id
	testing.expect_value(t, xor_bucket_index(a, b), ID_BITS)
	c := routing_contact(128, 0).id
	testing.expect_value(t, xor_bucket_index(a, c), 0)
	d := routing_contact(64, 0).id
	testing.expect_value(t, xor_bucket_index(a, d), 1)
	dist := distance(a, c)
	testing.expect_value(t, dist[0], u8(128))
	testing.expect_value(t, distance(a, a), Node_Id{})
}

@(test)
test_splits_only_own_bucket_and_caps_other :: proc(t: ^testing.T) {
	now := at_secs(0)
	table: Table
	defer table_destroy(&table)
	testing.expect(t, table_init(&table, Node_Id{}, now), "table init failed")
	for i in 1 ..= 30 {
		verified_contact(&table, routing_contact(128, u8(i)), now)
	}
	testing.expect_value(t, table_bucket_count(&table), 2)
	testing.expect_value(t, good_count(&table, now), BUCKET_K)
	for i in 1 ..= 20 {
		verified_contact(&table, routing_contact(0, u8(i)), now)
	}
	testing.expect(t, table_bucket_count(&table) > 2, "own bucket did not split further")
	for i in 0 ..< len(table.buckets) {
		testing.expect(t, table.buckets[i].len <= BUCKET_K, "bucket over capacity")
	}
	other128 := 0
	for i in 0 ..< len(table.buckets) {
		bucket := &table.buckets[i]
		if !bucket_contains(bucket, Node_Id{}) && bucket.prefix[0] == 128 {
			other128 += 1
		}
	}
	testing.expect_value(t, other128, 1)
}

@(test)
test_good_questionable_two_failures_and_replacement :: proc(t: ^testing.T) {
	now := at_secs(0)
	table: Table
	defer table_destroy(&table)
	testing.expect(t, table_init(&table, Node_Id{}, now), "table init failed")
	for i in 1 ..= 8 {
		verified_contact(&table, routing_contact(128, u8(i)), now)
	}
	later := at_secs(900)
	testing.expect_value(t, good_count(&table, later), 0)
	old, has_old := oldest_questionable(&table, later)
	testing.expect(t, has_old, "no questionable contact")
	fresh := routing_contact(128, 9)
	verified_contact(&table, fresh, later)
	mark_failed(&table, old, later)
	scratch: [BUCKET_K]Contact
	count := closest_nodes(&table, old.id, later, false, scratch[:])
	testing.expect(t, contains_contact(scratch[:count], old), "old gone after one failure")
	mark_failed(&table, old, later)
	count = closest_nodes(&table, old.id, later, false, scratch[:])
	testing.expect(t, !contains_contact(scratch[:count], old), "old kept after two failures")
	good_n := closest_nodes(&table, fresh.id, later, true, scratch[:])
	testing.expect(t, contains_contact(scratch[:good_n], fresh), "replacement not good")
	testing.expect(t, seen_query(&table, fresh, at_secs(900 + 899)), "seen_query false")
	testing.expect_value(t, good_count(&table, at_secs(900 + 901)), 1)
	testing.expect(t, !seen_query(&table, routing_contact(127, 10), later), "unknown contact seen")
}

contains_contact :: proc(list: []Contact, want: Contact) -> bool {
	for contact in list {
		if contact == want {
			return true
		}
	}
	return false
}

@(test)
test_closest_sorted_and_refresh_target :: proc(t: ^testing.T) {
	now := at_secs(0)
	table: Table
	defer table_destroy(&table)
	testing.expect(t, table_init(&table, Node_Id{}, now), "table init failed")
	for i in 1 ..= 20 {
		verified_contact(&table, routing_contact(128, u8(i)), now)
		verified_contact(&table, routing_contact(0, u8(i)), now)
	}
	target := routing_contact(0, 6).id
	scratch: [BUCKET_K]Contact
	count := closest_nodes(&table, target, now, true, scratch[:])
	testing.expect(t, count > 0, "no closest contacts")
	if count > 0 {
		testing.expect_value(t, scratch[0].id, target)
	}
	for i in 1 ..< count {
		testing.expect(t, !contact_less_than(scratch[i], scratch[i - 1], target), "closest not sorted")
	}
	later := at_secs(900)
	expected := 0
	for i in 0 ..< len(table.buckets) {
		if time.tick_diff(table.buckets[i].changed_at, later) >= FRESH_TIME {
			expected += 1
		}
	}
	random_id: Node_Id
	for i in 0 ..< 20 {
		random_id[i] = 0xff
	}
	for _ in 0 ..< expected {
		refreshed, ok := refresh_target(&table, random_id, later)
		if !testing.expect(t, ok, "refresh returned none") {
			break
		}
		index := find_bucket_index(&table, refreshed)
		testing.expect(t, index >= 0 && table.buckets[index].changed_at == later, "refresh target bucket not stamped")
	}
	_, none_ok := refresh_target(&table, random_id, later)
	testing.expect(t, !none_ok, "refresh should be exhausted")
}