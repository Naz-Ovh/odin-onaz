package upload

import "base:runtime"
import "core:os"
import "core:sync"
import "onaz:net/http/multipart"
import work_pool "onaz:task/work_pool"

// BUF_BYTES is the size of one write buffer of an upload.
BUF_BYTES :: 32 * 1024

// NUM_BUFS is the fixed number of write buffers of one upload.
NUM_BUFS :: 2

// MAX_TEXT_BYTES caps the total size of all text fields of one upload.
MAX_TEXT_BYTES :: 1024 * 1024

// HELD_INPUT_BOUND is the most input that can arrive before a pause takes effect.
// One body piece is a slice of the loop receive buffer (512 KiB, see RECEIVE_CAPACITY
// in lib/net/loop), so the held-back remainder of the piece that pauses an upload
// fits in this bound. The drain-before-read flow keeps held input at one piece.
HELD_INPUT_BOUND :: 512 * 1024

// Failure is one upload refusal with the answer the caller should send.
Failure :: struct {
	status:  u16,
	message: string,
}

// Name_Proc picks the final file name; user and ctx are opaque caller values.
Name_Proc :: proc(user: rawptr, ctx: rawptr, given: string, buf: []u8) -> string

// Resume_Proc runs on the pool keeper thread to resume the paused request.
Resume_Proc :: proc(data: rawptr)

// Release_Proc frees the caller wrapper after the keeper released the store.
Release_Proc :: proc(data: rawptr)

// Hook_Kind tells the test hook what the keeper is about to do.
Hook_Kind :: enum {
	Write,
	Finish,
	Cleanup,
}

// Test_Hook is called by the keeper before a write, a finish and a cleanup.
Test_Hook :: proc(folder: string, kind: Hook_Kind)

// Publish_Result is the outcome of one rename without replacement.
Publish_Result :: enum {
	Done,
	Exist,
	Failed,
}

// Config holds the route settings of one upload store.
Config :: struct {
	folder:    string,
	max_file:  u64,
	max_total: u64,
	max_text:  u64,
	max_files: int,
	types:     []string,
	name_proc: Name_Proc,
	name_user: rawptr,
}

// DEFAULT_MAX_UPLOADS is the upload limit of one app when its setting is zero.
@(private)
DEFAULT_MAX_UPLOADS :: 1024

// Tracker counts the stores of one app that are not freed yet and lists them for a stop.
// limit is the most stores at once; zero uses DEFAULT_MAX_UPLOADS.
Tracker :: struct {
	mu:     sync.Mutex,
	cond:   sync.Cond,
	active: int,
	limit:  int,
	head:   ^Store,
	tail:   ^Store,
}

// tracker_limit returns the upload limit of a tracker. The mutex need not be held.
@(private)
tracker_limit :: proc(tr: ^Tracker) -> int {
	if tr == nil || tr.limit == 0 {
		return DEFAULT_MAX_UPLOADS
	}
	return tr.limit
}

// tracker_checkout counts one more open store while the limit allows it.
tracker_checkout :: proc(tr: ^Tracker) -> bool {
	if tr == nil {
		return false
	}
	sync.mutex_lock(&tr.mu)
	defer sync.mutex_unlock(&tr.mu)
	if tr.active >= tracker_limit(tr) {
		return false
	}
	tr.active += 1
	return true
}

// tracker_register counts one store and lists it, or refuses once the limit is reached.
tracker_register :: proc(tr: ^Tracker, s: ^Store) -> bool {
	if tr == nil || s == nil {
		return false
	}
	sync.mutex_lock(&tr.mu)
	defer sync.mutex_unlock(&tr.mu)
	if tr.active >= tracker_limit(tr) {
		return false
	}
	tr.active += 1
	s.tracker_prev = nil
	s.tracker_next = tr.head
	if tr.head != nil {
		tr.head.tracker_prev = s
	} else {
		tr.tail = s
	}
	tr.head = s
	return true
}

// tracker_unlink takes one store out of the open list; its count falls at tracker_checkin.
tracker_unlink :: proc(tr: ^Tracker, s: ^Store) {
	if tr == nil || s == nil {
		return
	}
	sync.mutex_lock(&tr.mu)
	defer sync.mutex_unlock(&tr.mu)
	if s.tracker_prev != nil {
		s.tracker_prev.tracker_next = s.tracker_next
	} else if tr.head == s {
		tr.head = s.tracker_next
	}
	if s.tracker_next != nil {
		s.tracker_next.tracker_prev = s.tracker_prev
	} else if tr.tail == s {
		tr.tail = s.tracker_prev
	}
	s.tracker_prev = nil
	s.tracker_next = nil
}

// tracker_checkin counts one freed store; it runs only after the store is released.
tracker_checkin :: proc(tr: ^Tracker) {
	if tr == nil {
		return
	}
	sync.mutex_lock(&tr.mu)
	if tr.active > 0 {
		tr.active -= 1
	}
	if tr.active == 0 {
		sync.cond_broadcast(&tr.cond)
	}
	sync.mutex_unlock(&tr.mu)
}

// tracker_wait waits until every store of the tracker was freed and released.
tracker_wait :: proc(tr: ^Tracker) {
	if tr == nil {
		return
	}
	sync.mutex_lock(&tr.mu)
	for tr.active > 0 {
		sync.cond_wait(&tr.cond, &tr.mu)
	}
	sync.mutex_unlock(&tr.mu)
}

// tracker_handoff_cleanup_all hands every open store to cleanup, one at a time: a store
// whose job cannot start is cleaned up after unlocking, then the list is examined again.
tracker_handoff_cleanup_all :: proc(tr: ^Tracker) {
	if tr == nil {
		return
	}
	for {
		failed: ^Store
		sync.mutex_lock(&tr.mu)
		for s := tr.head; s != nil; s = s.tracker_next {
			sync.mutex_lock(&s.mu)
			if s.exiting {
				sync.mutex_unlock(&s.mu)
				continue
			}
			s.dead = true
			s.paused = false
			s.end_paused = false
			if !ensure_job_locked(s) {
				s.exiting = true
				failed = s
				sync.mutex_unlock(&s.mu)
				break
			}
			sync.mutex_unlock(&s.mu)
		}
		sync.mutex_unlock(&tr.mu)
		if failed == nil {
			return
		}
		exit_cleanup(failed)
	}
}

// set_test_hook installs the keeper test hook for stores made afterwards.
set_test_hook :: proc(hook: Test_Hook) {
	test_hook_value = hook
}

@(private)
test_hook_value: Test_Hook

@(private)
Part_Kind :: enum {
	None,
	File,
	Text,
}

@(private)
Desc_Kind :: enum {
	Write,
	Finish,
}

// Desc is one queued write or finish step for the keeper.
@(private)
Desc :: struct {
	kind: Desc_Kind,
	buf:  int,
	file: int,
	len:  int,
}

// Buf is one fixed write buffer of an upload.
@(private)
Buf :: struct {
	data: []u8,
	len:  int,
	file: int,
	busy: bool,
}

// Rec is one file of an upload on its way to disk.
Rec :: struct {
	field:        string,
	given:        string,
	content_type: string,
	final_name:   string,
	final_path:   string,
	temp_path:    string,
	bytes:        u64,
	handle:       ^os.File,
	linked:       bool,
	finished:     bool,
	random_name:  bool,
}

// Text_Pair is one finished text field.
Text_Pair :: struct {
	name:  string,
	value: string,
}

// Stash holds input back with a read position, copied once and freed when empty.
@(private)
Stash :: struct {
	buf: [dynamic]u8,
	pos: int,
}

// Store is the disk side of one multipart upload: the loop thread feeds it and short keeper jobs do disk work only while steps are queued.
// Loop only: parser, parser_done, fill_buf, fill_used, pairs, cur_text, cur_text_name, stashes, cur_kind, cur_file, cur_bytes, total_bytes, text_total. Job only: file handle writes. Fixed after new_store: cfg, alloc, pool, tracker, resume/release procs and data, test_hook.
// Under mu only: queue, q_head, bufs busy/len/file, work while job_active, processing, paused, end_paused, dead, free_idle, exiting, started, err; tracker links are under the tracker mutex.
// files is appended by the loop under mu; field, given, content_type and random_name then never change and bytes is loop-written under mu, while handle, linked, finished, final_name, final_path and temp_path change only under mu on the job.
// Buffer data is loop-written before its step is queued and job-read after it is taken, ordered by mu on the queue.
Store :: struct {
	cfg:           Config,
	alloc:         runtime.Allocator,
	pool:          ^work_pool.Pool,
	tracker:       ^Tracker,
	tracker_prev:  ^Store,
	tracker_next:  ^Store,
	parser:        multipart.Parser,
	mu:            sync.Mutex,
	queue:         [dynamic]Desc,
	q_head:        int,
	bufs:          [NUM_BUFS]Buf,
	fill_buf:      int,
	fill_used:     int,
	files:         [dynamic]Rec,
	pairs:         [dynamic]Text_Pair,
	cur_text:      [dynamic]u8,
	cur_text_name: string,
	stash:         Stash,
	data_stash:    Stash,
	work:          work_pool.Work,
	job_active:    bool,
	processing:    bool,
	started:       bool,
	paused:        bool,
	end_paused:    bool,
	dead:          bool,
	free_idle:     bool,
	exiting:       bool,
	parser_done:   bool,
	err:           Failure,
	cur_kind:      Part_Kind,
	cur_file:      int,
	cur_bytes:     u64,
	total_bytes:   u64,
	text_total:    u64,
	resume_run:    Resume_Proc,
	resume_data:   rawptr,
	release_run:   Release_Proc,
	release_data:  rawptr,
	test_hook:     Test_Hook,
}

// failure_of makes one refusal for an upload.
@(private)
failure_of :: proc(status: u16, message: string) -> Failure {
	return Failure{status = status, message = message}
}

// new_store makes one upload store without starting its keeper job.
new_store :: proc(cfg: Config, alloc: runtime.Allocator, pool: ^work_pool.Pool, tracker: ^Tracker, resume_run: Resume_Proc, resume_data: rawptr, release_run: Release_Proc, release_data: rawptr) -> (^Store, bool) {
	use_alloc := alloc
	if use_alloc.procedure == nil {
		use_alloc = context.allocator
	}
	s, err := new(Store, use_alloc)
	if err != nil {
		return nil, false
	}
	s^ = Store{
		cfg = cfg, alloc = use_alloc, pool = pool, tracker = tracker,
		fill_buf = -1, cur_file = -1,
		resume_run = resume_run, resume_data = resume_data,
		release_run = release_run, release_data = release_data,
		test_hook = test_hook_value,
	}
	s.queue.allocator = use_alloc
	s.files.allocator = use_alloc
	s.pairs.allocator = use_alloc
	s.cur_text.allocator = use_alloc
	s.stash.buf.allocator = use_alloc
	s.data_stash.buf.allocator = use_alloc
	return s, true
}

// start_store registers a store with its tracker, or refuses it over the upload limit.
// It submits no pool work; a job starts with the first queued step, cleanup or free.
start_store :: proc(s: ^Store) -> bool {
	if s == nil || s.pool == nil || s.tracker == nil || s.started {
		return false
	}
	if !tracker_register(s.tracker, s) {
		return false
	}
	s.started = true
	return true
}

// is_started tells whether a store was registered with its tracker.
is_started :: proc(s: ^Store) -> bool {
	return s != nil && s.started
}

// ensure_job_locked submits the keeper job of a store when none is queued or running.
// The mutex must be held. False means the pool is closed and no job will ever run.
@(private)
ensure_job_locked :: proc(s: ^Store) -> bool {
	if s.job_active {
		return true
	}
	if s.pool == nil {
		return false
	}
	s.job_active = true
	s.work = work_pool.Work{run = keeper_run, data = rawptr(s)}
	err := work_pool.pool_submit_accepted(s.pool, &s.work)
	if err == .Closed || err == .Invalid {
		s.job_active = false
		s.work = {}
		return false
	}
	// .Thread keeps the work queued in the pool; job_active stays set until it runs.
	return true
}

// store_error returns the first recorded failure, if one was recorded.
store_error :: proc(s: ^Store) -> Failure {
	if s == nil {
		return {}
	}
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	return s.err
}

// record_failure keeps the first failure of a store.
@(private)
record_failure :: proc(s: ^Store, status: u16, message: string) {
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	if s.err.status == 0 {
		s.err = Failure{status = status, message = message}
	}
}

// note_paused marks the request paused until a write buffer is free. It submits a
// keeper job when none runs, so a pause noted just after the last job ended is
// still resumed by that job instead of being lost.
note_paused :: proc(s: ^Store) {
	if s == nil {
		return
	}
	sync.mutex_lock(&s.mu)
	s.paused = true
	s.end_paused = false
	_ = ensure_job_locked(s)
	sync.mutex_unlock(&s.mu)
}

// note_paused_end marks the request paused until every file is finished.
note_paused_end :: proc(s: ^Store) {
	if s == nil {
		return
	}
	sync.mutex_lock(&s.mu)
	s.paused = true
	s.end_paused = true
	_ = ensure_job_locked(s)
	sync.mutex_unlock(&s.mu)
}

// can_resume_locked tells whether paused input can move again. The mutex must be held.
@(private)
can_resume_locked :: proc(s: ^Store) -> bool {
	if s.end_paused {
		if s.processing || !queue_empty_locked(s) {
			return false
		}
		for rec in s.files {
			if !rec.finished {
				return false
			}
		}
		return true
	}
	for buf in s.bufs {
		if !buf.busy {
			return true
		}
	}
	return !s.processing && queue_empty_locked(s)
}

// take_resume_locked clears one pause that can move again. The mutex must be held.
@(private)
take_resume_locked :: proc(s: ^Store) -> (run: Resume_Proc, data: rawptr, ok: bool) {
	if !s.paused || s.dead {
		return nil, nil, false
	}
	if s.err.status == 0 && !can_resume_locked(s) {
		return nil, nil, false
	}
	s.paused = false
	s.end_paused = false
	return s.resume_run, s.resume_data, true
}

// take_resume_if_idle clears the pause when input can move again right away.
take_resume_if_idle :: proc(s: ^Store) -> bool {
	if s == nil {
		return false
	}
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	_, _, ok := take_resume_locked(s)
	return ok
}

// queue_empty_locked tells whether the keeper queue is empty. The mutex must be held.
@(private)
queue_empty_locked :: proc(s: ^Store) -> bool {
	return len(s.queue) - s.q_head <= 0
}

// handoff_cleanup gives the whole store to the keeper for removal and freeing.
handoff_cleanup :: proc(s: ^Store) {
	if s == nil {
		return
	}
	sync.mutex_lock(&s.mu)
	if s.exiting {
		sync.mutex_unlock(&s.mu)
		return
	}
	s.dead = true
	s.paused = false
	s.end_paused = false
	queued := ensure_job_locked(s)
	if !queued {
		s.exiting = true
	}
	sync.mutex_unlock(&s.mu)
	if !queued {
		exit_cleanup(s)
	}
}

// handoff_free gives the whole store to the keeper for freeing only.
handoff_free :: proc(s: ^Store) {
	if s == nil {
		return
	}
	sync.mutex_lock(&s.mu)
	if s.exiting {
		sync.mutex_unlock(&s.mu)
		return
	}
	s.free_idle = true
	queued := ensure_job_locked(s)
	if !queued {
		s.exiting = true
	}
	sync.mutex_unlock(&s.mu)
	if !queued {
		store_exit(s)
	}
}

// ready_to_finish tells whether parsing ended and every file is linked.
ready_to_finish :: proc(s: ^Store) -> bool {
	if s == nil {
		return false
	}
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	if !s.parser_done || s.processing || !queue_empty_locked(s) {
		return false
	}
	if len(s.stash.buf) - s.stash.pos > 0 || len(s.data_stash.buf) - s.data_stash.pos > 0 {
		return false
	}
	for rec in s.files {
		if !rec.finished {
			return false
		}
	}
	return true
}

// files_list returns the file records; loop thread only, after ready_to_finish.
files_list :: proc(s: ^Store) -> []Rec {
	if s == nil {
		return nil
	}
	return s.files[:]
}

// pairs_list returns the finished text fields; loop thread only.
pairs_list :: proc(s: ^Store) -> []Text_Pair {
	if s == nil {
		return nil
	}
	return s.pairs[:]
}

// free_now releases a store that was never registered; no disk work ran for it.
free_now :: proc(s: ^Store) {
	if s == nil {
		return
	}
	destroy_contents(s)
	free(s, s.alloc)
}

// destroy_contents releases the parser, buffers and texts of a store.
@(private)
destroy_contents :: proc(s: ^Store) {
	multipart.parser_destroy(&s.parser)
	for i in 0 ..< NUM_BUFS {
		if s.bufs[i].data != nil {
			delete(s.bufs[i].data, s.alloc)
			s.bufs[i].data = nil
		}
	}
	if s.queue.allocator.procedure != nil {
		delete(s.queue)
	}
	if s.files.allocator.procedure != nil {
		for rec in s.files {
			delete_texts(s.alloc, rec.field, rec.given, rec.content_type, rec.final_name, rec.final_path, rec.temp_path)
		}
		delete(s.files)
	}
	if s.pairs.allocator.procedure != nil {
		for pair in s.pairs {
			delete_texts(s.alloc, pair.name, pair.value)
		}
		delete(s.pairs)
	}
	if s.cur_text.allocator.procedure != nil {
		delete(s.cur_text)
	}
	delete_texts(s.alloc, s.cur_text_name)
	stash_release(&s.stash)
	stash_release(&s.data_stash)
}
