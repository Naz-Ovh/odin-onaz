// Paced: a buffered output file that pushes its data to disk every
// PUSH_STEP bytes on a helper thread, so the OS cache never holds
// gigabytes and then blocks the writer (the Rust original measured a
// 2 GB join with the same total time and a 3.6 s longest pause instead
// of 20 s; see io.rs in the Rust crate).
//
// Concurrency shape (deliberately different from Rust's thread-per-push
// spawn): one long-lived worker thread and a bounded queue of at most
// one outstanding sync job. The mutex is held only to inspect or update
// queue state, for short critical sections; the worker never holds it
// across os.sync, and the writer waits on the condition variable (which
// releases the mutex) instead of holding the lock across the wait.
//
// A Paced_Writer must not be copied after paced_new (it owns a thread
// whose context points at it, plus a mutex/condvar pinned to its
// address). The caller keeps ownership of the original file: finish
// stops the worker and leaves the file open for patching, as Rust's
// into_file did.

package mux

import "base:runtime"
import "core:os"
import "core:sync"
import "core:thread"

// PACED_PUSH_STEP: every this many bytes a sync job is queued.
PACED_PUSH_STEP :: 64 << 20
// PACED_BUFFER_SIZE is the bounded write buffer.
PACED_BUFFER_SIZE :: 1 << 20

Paced_Writer :: struct {
	file:       ^os.File,
	sync_file:  ^os.File,
	buffer:     []byte,
	buffer_len: int,
	written:    u64,
	pushed:     u64,
	// Guarded by mutex: pending is the bounded queue (at most one job,
	// running or queued), shutdown asks the worker to exit once the
	// queue is empty, sync_err remembers the first sync failure.
	mutex:        sync.Mutex,
	cond:         sync.Cond,
	pending:      bool,
	shutdown:     bool,
	sync_err:     os.Error,
	has_sync_err: bool,
	thread:       ^thread.Thread,
	stopped:      bool,
	allocator:    runtime.Allocator,
}

paced_worker :: proc(th: ^thread.Thread) {
	defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
	writer := (^Paced_Writer)(th.data)
	for {
		sync.mutex_lock(&writer.mutex)
		for !writer.pending && !writer.shutdown {
			sync.cond_wait(&writer.cond, &writer.mutex)
		}
		if writer.shutdown && !writer.pending {
			sync.mutex_unlock(&writer.mutex)
			break
		}
		sync_file := writer.sync_file
		sync.mutex_unlock(&writer.mutex)
		// Disk I/O happens here, with no lock held.
		sync_err := os.sync(sync_file)
		sync.mutex_lock(&writer.mutex)
		if sync_err != nil && !writer.has_sync_err {
			writer.sync_err = sync_err
			writer.has_sync_err = true
		}
		writer.pending = false
		sync.cond_broadcast(&writer.cond)
		sync.mutex_unlock(&writer.mutex)
	}
}

// paced_new starts a writer over file (created/truncated by the caller).
// The writer takes a clone of the file for the sync worker; the caller
// still owns and closes the original file after paced_finish.
paced_new :: proc(file: ^os.File, writer: ^Paced_Writer, allocator := context.allocator) -> Error {
	buffer, berr := make([]byte, PACED_BUFFER_SIZE, allocator)
	if berr != nil {
		return berr
	}
	sync_file, cerr := os.clone(file)
	if cerr != nil {
		delete(buffer, allocator)
		return cerr
	}
	writer^ = Paced_Writer{
		file = file,
		sync_file = sync_file,
		buffer = buffer,
		allocator = allocator,
	}
	worker := thread.create(paced_worker)
	if worker == nil {
		_ = os.close(sync_file)
		delete(buffer, allocator)
		writer^ = {}
		return Mux_Error.Overflow
	}
	worker.data = rawptr(writer)
	// Carry only the caller's logger; paced_worker frees its own
	// default temp arena on exit (core:thread leaves that to us once
	// init_context is set).
	thread_ctx := runtime.default_context()
	thread_ctx.logger = context.logger
	worker.init_context = thread_ctx
	writer.thread = worker
	thread.start(worker)
	return nil
}

paced_flush_buffer :: proc(writer: ^Paced_Writer) -> Error {
	if writer.buffer_len == 0 {
		return nil
	}
	to_write := writer.buffer[:writer.buffer_len]
	written_now := 0
	for written_now < len(to_write) {
		n, werr := os.write(writer.file, to_write[written_now:])
		if n > 0 {
			written_now += n
		}
		if werr != nil {
			// Keep the unwritten tail buffered for a later retry call.
			if written_now > 0 {
				copy(writer.buffer, to_write[written_now:])
				writer.buffer_len = len(to_write) - written_now
			}
			return werr
		}
		if n == 0 {
			return Mux_Error.Changed_Size
		}
	}
	writer.buffer_len = 0
	return nil
}

// paced_write buffers data, flushing to the file when the bounded
// buffer fills and queuing a disk sync every PACED_PUSH_STEP bytes.
paced_write :: proc(writer: ^Paced_Writer, data: []byte) -> Error {
	if writer.stopped {
		return Mux_Error.Changed_Size
	}
	sync.mutex_lock(&writer.mutex)
	has_err := writer.has_sync_err
	sync_err := writer.sync_err
	sync.mutex_unlock(&writer.mutex)
	if has_err {
		return sync_err
	}
	remaining := data
	for len(remaining) > 0 {
		if writer.buffer_len == len(writer.buffer) {
			if ferr := paced_flush_buffer(writer); ferr != nil {
				return ferr
			}
		}
		if writer.buffer_len == 0 && len(remaining) >= len(writer.buffer) {
			// Large write: straight to the file, still bounded by the
			// caller's own slice.
			written_now := 0
			for written_now < len(remaining) {
				n, werr := os.write(writer.file, remaining[written_now:])
				if n > 0 {
					written_now += n
				}
				if werr != nil {
					return werr
				}
				if n == 0 {
					return Mux_Error.Changed_Size
				}
			}
			next_written, add_ok := checked_add_u64(writer.written, u64(written_now))
			if !add_ok {
				return Mux_Error.Overflow
			}
			writer.written = next_written
			remaining = remaining[written_now:]
		} else {
			space := len(writer.buffer) - writer.buffer_len
			take_count := min(space, len(remaining))
			copy(writer.buffer[writer.buffer_len:], remaining[:take_count])
			writer.buffer_len += take_count
			next_written, add_ok := checked_add_u64(writer.written, u64(take_count))
			if !add_ok {
				return Mux_Error.Overflow
			}
			writer.written = next_written
			remaining = remaining[take_count:]
		}
	}
	if writer.written - writer.pushed >= PACED_PUSH_STEP {
		return paced_sync_step(writer)
	}
	return nil
}

// paced_sync_step flushes the buffer and queues one sync job, waiting
// first for any previous job to finish (at most one outstanding, so at
// most two steps are ever unwritten, counting the queued one).
paced_sync_step :: proc(writer: ^Paced_Writer) -> Error {
	if ferr := paced_flush_buffer(writer); ferr != nil {
		return ferr
	}
	sync.mutex_lock(&writer.mutex)
	for writer.pending {
		sync.cond_wait(&writer.cond, &writer.mutex)
	}
	if writer.has_sync_err {
		sync_err := writer.sync_err
		sync.mutex_unlock(&writer.mutex)
		return sync_err
	}
	writer.pending = true
	sync.cond_signal(&writer.cond)
	sync.mutex_unlock(&writer.mutex)
	writer.pushed = writer.written
	return nil
}

// paced_wait_idle blocks until no sync job is outstanding.
paced_wait_idle :: proc(writer: ^Paced_Writer) -> Error {
	sync.mutex_lock(&writer.mutex)
	for writer.pending {
		sync.cond_wait(&writer.cond, &writer.mutex)
	}
	has_err := writer.has_sync_err
	sync_err := writer.sync_err
	sync.mutex_unlock(&writer.mutex)
	if has_err {
		return sync_err
	}
	return nil
}

paced_stop_worker :: proc(writer: ^Paced_Writer) {
	if writer.stopped {
		return
	}
	sync.mutex_lock(&writer.mutex)
	writer.shutdown = true
	sync.cond_broadcast(&writer.cond)
	sync.mutex_unlock(&writer.mutex)
	if writer.thread != nil {
		thread.join(writer.thread)
		thread.destroy(writer.thread)
		writer.thread = nil
	}
	writer.stopped = true
}

// paced_finish flushes, waits for the last sync, stops the worker, and
// closes the sync clone. The original file stays open for patching.
paced_finish :: proc(writer: ^Paced_Writer) -> Error {
	if writer.stopped {
		return nil
	}
	flush_err := paced_flush_buffer(writer)
	wait_err := paced_wait_idle(writer)
	paced_stop_worker(writer)
	if writer.sync_file != nil {
		_ = os.close(writer.sync_file)
		writer.sync_file = nil
	}
	if len(writer.buffer) > 0 {
		delete(writer.buffer, writer.allocator)
		writer.buffer = nil
	}
	writer.buffer_len = 0
	if flush_err != nil {
		return flush_err
	}
	if wait_err != nil {
		return wait_err
	}
	sync.mutex_lock(&writer.mutex)
	has_err := writer.has_sync_err
	sync_err := writer.sync_err
	sync.mutex_unlock(&writer.mutex)
	if has_err {
		return sync_err
	}
	return nil
}

// paced_abort stops the worker without flushing; used on error paths.
// The worker finishes any sync already running before exiting.
paced_abort :: proc(writer: ^Paced_Writer) {
	if writer.stopped {
		return
	}
	paced_stop_worker(writer)
	if writer.sync_file != nil {
		_ = os.close(writer.sync_file)
		writer.sync_file = nil
	}
	if len(writer.buffer) > 0 {
		delete(writer.buffer, writer.allocator)
		writer.buffer = nil
	}
	writer.buffer_len = 0
}