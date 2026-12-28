package task_stack

import "core:sync"
import "core:testing"
import "core:thread"
import "core:mem"

HANDOFFS :: 8000
HANDOFF_TASKS :: 1000
HANDOFF_THREADS :: 8

@(private = "file")
Handoff_Task :: struct {
	stack:   Stack,
	main_sp: rawptr,
	task_sp: rawptr,
	steps:   int,
	rounds:  int,
	runs:    int,
}

@(private = "file")
Pool_Thread_Ctx :: struct {
	pool: ^Pool,
	bad:  int,
}

@(private = "file")
pool_thread_entry :: proc "c" () {
}

@(private = "file")
pool_thread_worker :: proc(t: ^thread.Thread) {
	ctx := (^Pool_Thread_Ctx)(t.data)
	stacks: [LOCAL_WARM_STACKS]Stack
	for &s in stacks {
		value, err := stack_acquire(ctx.pool, pool_thread_entry)
		if err != nil {
			sync.atomic_add(&ctx.bad, 1)
			continue
		}
		s = value
	}
	for &s in stacks {
		stack_release(ctx.pool, &s)
	}
	if t.user_index % 2 == 0 {
		pool_flush()
	}
}

@(test)
test_pool_threads_finish_before_destroy :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	pool: Pool
	testing.expect_value(t, pool_init(&pool, DEFAULT_STACK_SIZE, mem.tracking_allocator(&track)), nil)
	ctx := Pool_Thread_Ctx{pool = &pool}
	threads: [8]^thread.Thread
	for &th, i in threads {
		th = thread.create(pool_thread_worker)
		th.data = &ctx
		th.user_index = i
		thread.start(th)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, sync.atomic_load(&ctx.bad), 0)
	pool_destroy(&pool)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(private = "file", thread_local)
handoff_entering: ^Handoff_Task

@(private = "file")
handoff_entry :: proc "c" () {
	task := handoff_entering
	local := 0
	acc := 0
	for {
		local += 1
		acc += local
		task.steps = local
		task.rounds = acc
		switch_to(&task.task_sp, task.main_sp)
	}
}

@(private = "file")
Handoff_Queue :: struct {
	lock:  sync.Mutex,
	cond:  sync.Cond,
	items: [dynamic]^Handoff_Task,
	closed: bool,
}

@(private = "file")
Handoff_Ctx :: struct {
	queue:  Handoff_Queue,
	claims: int,
	done:   int,
	bad:    int,
}

@(private = "file")
handoff_worker :: proc(t: ^thread.Thread) {
	ctx := (^Handoff_Ctx)(t.data)
	q := &ctx.queue
	for {
		sync.lock(&q.lock)
		for len(q.items) == 0 && !q.closed {
			sync.cond_wait(&q.cond, &q.lock)
		}
		if len(q.items) == 0 {
			sync.unlock(&q.lock)
			break
		}
		task := q.items[0]
		for i in 1 ..< len(q.items) {
			q.items[i - 1] = q.items[i]
		}
		pop(&q.items)
		sync.unlock(&q.lock)
		if sync.atomic_add(&ctx.claims, 1) >= HANDOFFS {
			sync.lock(&q.lock)
			_, _ = append(&q.items, task)
			q.closed = true
			sync.cond_broadcast(&q.cond)
			sync.unlock(&q.lock)
			break
		}
		handoff_entering = task
		switch_to(&task.main_sp, task.task_sp)
		// The task is stopped here. Only this thread may touch it until it is queued again.
		if task.steps != task.runs + 1 || task.rounds != task.steps * (task.steps + 1) / 2 {
			sync.atomic_add(&ctx.bad, 1)
		}
		task.runs += 1
		done := sync.atomic_add(&ctx.done, 1) + 1
		sync.lock(&q.lock)
		_, aerr := append(&q.items, task)
		if aerr != nil {
			sync.atomic_add(&ctx.bad, 1)
		}
		if done >= HANDOFFS {
			q.closed = true
		}
		sync.cond_broadcast(&q.cond)
		sync.unlock(&q.lock)
	}
}

@(test)
test_stacks_passed_between_8_threads :: proc(t: ^testing.T) {
	when ODIN_OS == .Linux || ODIN_OS == .Darwin || ODIN_OS == .Windows {
		pool: Pool
		testing.expect_value(t, pool_init(&pool), nil)
		defer pool_destroy(&pool)
		tasks := make([]Handoff_Task, HANDOFF_TASKS)
		defer delete(tasks)
		ctx: Handoff_Ctx
		for i in 0 ..< HANDOFF_TASKS {
			s, err := stack_acquire(&pool, handoff_entry)
			testing.expect_value(t, err, nil)
			tasks[i].stack = s
			tasks[i].task_sp = s.sp
			_, aerr := append(&ctx.queue.items, &tasks[i])
			testing.expect_value(t, aerr, nil)
		}
		threads := make([]^thread.Thread, HANDOFF_THREADS)
		defer delete(threads)
		for i in 0 ..< HANDOFF_THREADS {
			threads[i] = thread.create(handoff_worker)
			threads[i].data = &ctx
			thread.start(threads[i])
		}
		for th in threads {
			thread.join(th)
			thread.destroy(th)
		}
		testing.expect_value(t, sync.atomic_load(&ctx.done), HANDOFFS)
		testing.expect_value(t, sync.atomic_load(&ctx.bad), 0)
		sum := 0
		for &task in tasks {
			testing.expect(t, task.runs > 0)
			testing.expect_value(t, task.steps, task.runs)
			sum += task.steps
		}
		testing.expect_value(t, sum, HANDOFFS)
		for &task in tasks {
			stack_release(&pool, &task.stack)
		}
		delete(ctx.queue.items)
	}
}
