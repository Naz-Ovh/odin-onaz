package async

import "core:sync"
import "core:testing"
import "core:time"

// serial_mu runs the tests one at a time, because the runtime is one global per process.
serial_mu: sync.Mutex

// serial_run holds serial_mu for one test body and gives it a 20 second time limit.
serial_run :: proc(t: ^testing.T, body: proc(t: ^testing.T)) {
	testing.set_fail_timeout(t, 20 * time.Second)
	sync.mutex_lock(&serial_mu)
	defer sync.mutex_unlock(&serial_mu)
	body(t)
}

@(test)
test_results_all_arities :: proc(t: ^testing.T) {
	serial_run(t, test_results_all_arities_body)
}

@(test)
test_nested_await :: proc(t: ^testing.T) {
	serial_run(t, test_nested_await_body)
}

@(test)
test_await_finished_running_and_in_thread :: proc(t: ^testing.T) {
	serial_run(t, test_await_finished_running_and_in_thread_body)
}

@(test)
test_two_finish_at_same_moment :: proc(t: ^testing.T) {
	serial_run(t, test_two_finish_at_same_moment_body)
}

@(test)
test_sleep_order :: proc(t: ^testing.T) {
	serial_run(t, test_sleep_order_body)
}

@(test)
test_ten_thousand_yielding_tasks :: proc(t: ^testing.T) {
	serial_run(t, test_ten_thousand_yielding_tasks_body)
}

@(test)
test_temp_allocator_moves :: proc(t: ^testing.T) {
	serial_run(t, test_temp_allocator_moves_body)
}

@(test)
test_detach_and_stop :: proc(t: ^testing.T) {
	serial_run(t, test_detach_and_stop_body)
}

@(test)
test_stop_with_sleeping_ready_running_and_restart :: proc(t: ^testing.T) {
	serial_run(t, test_stop_with_sleeping_ready_running_and_restart_body)
}

@(test)
test_stop_cleans_detached_tasks :: proc(t: ^testing.T) {
	serial_run(t, test_stop_cleans_detached_tasks_body)
}

@(test)
test_creation_failure_runs_inline :: proc(t: ^testing.T) {
	serial_run(t, test_creation_failure_runs_inline_body)
}

@(test)
test_blocked_thread_tasks_do_not_stop_others :: proc(t: ^testing.T) {
	serial_run(t, test_blocked_thread_tasks_do_not_stop_others_body)
}

@(test)
test_sleep_and_yield_on_plain_threads :: proc(t: ^testing.T) {
	serial_run(t, test_sleep_and_yield_on_plain_threads_body)
}

@(test)
test_worker_started_counter :: proc(t: ^testing.T) {
	serial_run(t, test_worker_started_counter_body)
}

@(test)
test_sleep_with_shrink_option :: proc(t: ^testing.T) {
	serial_run(t, test_sleep_with_shrink_option_body)
}

@(test)
test_workers_one_no_extra :: proc(t: ^testing.T) {
	serial_run(t, test_workers_one_no_extra_body)
}

@(test)
test_restart_100 :: proc(t: ^testing.T) {
	serial_run(t, test_restart_100_body)
}

@(test)
test_header_size :: proc(t: ^testing.T) {
	serial_run(t, test_header_size_body)
}

@(test)
test_runs_meanwhile :: proc(t: ^testing.T) {
	serial_run(t, test_runs_meanwhile_body)
}

@(test)
test_stop_with_sleeping_tasks :: proc(t: ^testing.T) {
	serial_run(t, test_stop_with_sleeping_tasks_body)
}
