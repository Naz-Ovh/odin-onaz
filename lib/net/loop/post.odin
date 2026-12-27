package loop

import "base:intrinsics"
import "core:sync"

// Post_Hook runs on the loop's thread. The post may be reused or freed inside it.
Post_Hook :: proc(l: ^Loop, p: ^Post)

// Post is owned by the caller and lives until it has run. Any thread may post it.
// It is a list link, so posting never allocates and is never refused for lack of room.
Post :: struct {
	run:  Post_Hook,
	data: rawptr,
	// The loop owns this field until the post has run. Never write it.
	next: ^Post,
}

// The head of the lock-free stack is nil (not started or destroyed), this sentinel (open, no
// post) or the newest post. A poster links with a Release compare-and-swap and the loop takes
// the whole list with one Acquire exchange, so the loop sees every field of every post: later
// links are read-modify-writes of the same head. Only the poster that replaces the sentinel
// wakes the loop. Posts linked after the exchange start a new list and wake it again.
@(private = "file")
post_empty: Post

// loop_post queues p to run on the loop's thread. Any thread may call it. Posts of one thread
// run in order, and a post that posts again runs in the next turn. `.Closed`: the loop is
// destroyed or not started, nothing queued. `.System`: queued, but the wake failed; it runs by
// the next 4 s sweep. Posts queued at loop_destroy are dropped. See README.md, "Timers and posts".
@(require_results)
loop_post :: proc(l: ^Loop, p: ^Post) -> Error {
	if l == nil || p == nil || p.run == nil {
		return .Invalid
	}
	head := sync.atomic_load_explicit(&l.post_head, .Relaxed)
	for {
		if head == nil {
			return .Closed
		}
		p.next = head
		swapped: bool
		head, swapped = sync.atomic_compare_exchange_weak_explicit(&l.post_head, head, p, .Release, .Relaxed)
		if swapped {
			break
		}
	}
	// p may have run and been freed already. Only locals are used from here on.
	if head != &post_empty {
		return .None
	}
	// Destroy waits for `wakers` to drop to zero before it closes the descriptors. The
	// Seq_Cst pair makes sure one side sees the other: either we see the close and skip
	// the wake, or destroy sees us and waits.
	_ = sync.atomic_add_explicit(&l.wakers, 1, .Seq_Cst)
	defer _ = sync.atomic_sub_explicit(&l.wakers, 1, .Release)
	if sync.atomic_load_explicit(&l.post_head, .Seq_Cst) == nil {
		return .None
	}
	return backend_wakeup(&l.backend)
}

// post_pending tells whether a post waits to run.
@(private = "package")
post_pending :: #force_inline proc(l: ^Loop) -> bool {
	head := sync.atomic_load_explicit(&l.post_head, .Relaxed)
	return head != &post_empty && head != nil
}

// post_start opens the loop for posts.
@(private = "package")
post_start :: proc(l: ^Loop) {
	sync.atomic_store_explicit(&l.post_head, &post_empty, .Release)
}

// run_posts runs the posts that wait now, oldest first. Owner thread only.
@(private = "package")
run_posts :: proc(l: ^Loop) {
	if !post_pending(l) {
		return
	}
	newest := sync.atomic_exchange_explicit(&l.post_head, &post_empty, .Acquire)
	// The stack holds the newest post first. Turn it around to run the oldest first.
	oldest: ^Post
	for p := newest; p != &post_empty; {
		next := p.next
		p.next = oldest
		oldest = p
		p = next
	}
	for p := oldest; p != nil; {
		// Read the link first: the post may be freed inside run.
		next := p.next
		p.run(l, p)
		p = next
	}
}

// post_close drops the waiting posts and refuses new ones. It waits for posters that are
// in the middle of waking the loop, so the descriptors can be closed afterwards.
@(private = "package")
post_close :: proc(l: ^Loop) {
	_ = sync.atomic_exchange_explicit(&l.post_head, nil, .Seq_Cst)
	for sync.atomic_load_explicit(&l.wakers, .Acquire) != 0 {
		intrinsics.cpu_relax()
	}
}
