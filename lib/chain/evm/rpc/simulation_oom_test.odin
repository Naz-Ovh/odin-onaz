package evm_rpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"

@(test)
test_simulation_combined_scratch_then_growth_oom :: proc(t: ^testing.T) {
	slots: [5]Storage_Override
	accounts: [5]State_Override_Account
	for i in 0 ..< 5 {
		slots[i] = Storage_Override{slot = sim_test_hash_n(u8(i + 1)), value = sim_test_hash_n(9)}
		accounts[i] = State_Override_Account{
			address = sim_test_addr_n(u8(i + 1)),
			state   = slots[i:i + 1],
		}
	}
	accounts[0].state = slots[:]
	params := Eth_Call_Params{
		call            = Call_Request{to = sim_test_addr(SIM_ADDR_A_HEX)},
		block           = Block_Tag_Name.Latest,
		state_overrides = Maybe(State_Overrides)(accounts[:]),
	}

	scratch_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&scratch_track, context.allocator)
	defer mem.tracking_allocator_destroy(&scratch_track)
	scratch_alloc := mem.tracking_allocator(&scratch_track)

	builder_state := Simulation_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	builder_alloc := runtime.Allocator{procedure = simulation_test_alloc_proc, data = &builder_state}
	b, b_err := strings.builder_make_len_cap(0, len(SIM_PREFIX), builder_alloc)
	testing.expect(t, b_err == nil)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, SIM_PREFIX)
	start_len := len(b.buf)
	start_cap := cap(b.buf)
	start_raw := raw_data(b.buf)
	start_proc := b.buf.allocator.procedure
	start_data := b.buf.allocator.data

	// Validation scratch succeeds and frees; the following growth allocation
	// fails and must leave the builder exactly as it was.
	builder_state.fail_at = builder_state.alloc_count
	scratch_before := scratch_track.total_allocation_count
	err := eth_call_params_write(&b, params, scratch_alloc)
	testing.expect_value(t, err, .Allocation_Failed)
	testing.expect_value(t, len(b.buf), start_len)
	testing.expect_value(t, cap(b.buf), start_cap)
	testing.expect(t, raw_data(b.buf) == start_raw)
	testing.expect(t, b.buf.allocator.procedure == start_proc && b.buf.allocator.data == start_data)
	testing.expect_value(t, strings.to_string(b), SIM_PREFIX)
	testing.expect(t, scratch_track.total_allocation_count - scratch_before >= 2)
	testing.expect_value(t, len(scratch_track.allocation_map), 0)
}

@(test)
test_simulation_rollback_partial_write_restores_builder :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	b, b_err := strings.builder_make_len_cap(0, len(SIM_PREFIX), ta)
	testing.expect(t, b_err == nil)
	strings.write_string(&b, SIM_PREFIX)
	start_len := len(b.buf)
	start_cap := cap(b.buf)
	old_allocator := b.buf.allocator
	old_proc := old_allocator.procedure
	old_data := old_allocator.data

	grow_err := strings.builder_grow(&b, start_len + 128)
	testing.expect(t, grow_err == nil)
	strings.write_string(&b, "partial-write")
	simulation_builder_rollback(&b, start_len, start_cap, old_allocator, true)
	testing.expect_value(t, len(b.buf), start_len)
	testing.expect_value(t, cap(b.buf), start_cap)
	testing.expect_value(t, strings.to_string(b), SIM_PREFIX)
	testing.expect(t, b.buf.allocator.procedure == old_proc && b.buf.allocator.data == old_data)
	strings.builder_destroy(&b)
	testing.expect_value(t, len(track.allocation_map), 0)
}
