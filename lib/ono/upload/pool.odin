package upload

import "core:os"
import "core:sync"
import work_pool "onaz:task/work_pool"

// keeper_run is one pool job run of a store; jobs run only while steps are queued.
@(private)
keeper_run :: proc(w: ^work_pool.Work) {
	s := cast(^Store)w.data
	keeper_loop(s)
}

// keeper_loop writes and finishes files until the queue is empty, then ends under mu.
@(private)
keeper_loop :: proc(s: ^Store) {
	for {
		sync.mutex_lock(&s.mu)
		if s.dead {
			s.exiting = true
			sync.mutex_unlock(&s.mu)
			exit_cleanup(s)
			return
		}
		if s.free_idle && !s.processing && queue_empty_locked(s) {
			s.exiting = true
			sync.mutex_unlock(&s.mu)
			store_exit(s)
			return
		}
		if !queue_empty_locked(s) {
			desc := s.queue[s.q_head]
			s.q_head += 1
			if s.q_head >= len(s.queue) {
				clear(&s.queue)
				s.q_head = 0
			}
			s.processing = true
			sync.mutex_unlock(&s.mu)
			ok := process_desc(s, desc)
			sync.mutex_lock(&s.mu)
			s.processing = false
			if desc.kind == .Write && desc.buf >= 0 && desc.buf < NUM_BUFS {
				s.bufs[desc.buf].busy = false
				s.bufs[desc.buf].len = 0
			}
			if !ok {
				clear_queue_locked(s)
			}
			resume_run, resume_data, should_resume := take_resume_locked(s)
			sync.mutex_unlock(&s.mu)
			if should_resume && resume_run != nil {
				resume_run(resume_data)
			}
			continue
		}
		resume_run, resume_data, should_resume := take_resume_locked(s)
		if should_resume {
			sync.mutex_unlock(&s.mu)
			if resume_run != nil {
				resume_run(resume_data)
			}
			continue
		}
		// Nothing is left to do: end this job under mu, so the next queued step,
		// cleanup or free submits a fresh job and no step is lost.
		s.job_active = false
		sync.mutex_unlock(&s.mu)
		return
	}
}

// exit_cleanup removes the files of a dead store and ends it.
@(private)
exit_cleanup :: proc(s: ^Store) {
	run_test_hook(s, .Cleanup)
	cleanup_files(s)
	store_exit(s)
}

// store_exit ends a store: unlisted, contents freed, wrapper released, tracker counted last.
@(private)
store_exit :: proc(s: ^Store) {
	tracker := s.tracker
	release_run := s.release_run
	release_data := s.release_data
	alloc := s.alloc
	tracker_unlink(tracker, s)
	destroy_contents(s)
	free(s, alloc)
	if release_run != nil {
		release_run(release_data)
	}
	tracker_checkin(tracker)
}

// clear_queue_locked drops queued steps and frees their buffers. The mutex must be held.
@(private)
clear_queue_locked :: proc(s: ^Store) {
	for i in s.q_head ..< len(s.queue) {
		desc := s.queue[i]
		if desc.kind == .Write && desc.buf >= 0 && desc.buf < NUM_BUFS {
			s.bufs[desc.buf].busy = false
			s.bufs[desc.buf].len = 0
		}
	}
	clear(&s.queue)
	s.q_head = 0
}

// process_desc runs one queued step on the keeper thread.
@(private)
process_desc :: proc(s: ^Store, desc: Desc) -> bool {
	switch desc.kind {
	case .Write:
		run_test_hook(s, .Write)
		return write_desc(s, desc)
	case .Finish:
		run_test_hook(s, .Finish)
		return finish_desc(s, desc.file)
	}
	return true
}

// run_test_hook calls the test hook of a store when one is installed.
@(private)
run_test_hook :: proc(s: ^Store, kind: Hook_Kind) {
	if s.test_hook != nil {
		s.test_hook(s.cfg.folder, kind)
	}
}

// write_desc writes one buffer to its temporary file.
@(private)
write_desc :: proc(s: ^Store, desc: Desc) -> bool {
	if desc.buf < 0 || desc.buf >= NUM_BUFS || desc.file < 0 {
		record_failure(s, 500, "could not save file")
		return false
	}
	data := s.bufs[desc.buf].data[:desc.len]
	handle, ok := open_rec(s, desc.file)
	if !ok {
		return false
	}
	sent := 0
	for sent < len(data) {
		n, werr := os.write(handle, data[sent:])
		if werr != nil || n <= 0 {
			record_failure(s, 500, "could not save file")
			return false
		}
		sent += n
	}
	return true
}

// finish_desc syncs, closes and publishes one finished temporary file.
@(private)
finish_desc :: proc(s: ^Store, idx: int) -> bool {
	if idx < 0 {
		record_failure(s, 500, "could not save file")
		return false
	}
	sync.mutex_lock(&s.mu)
	if idx >= len(s.files) {
		sync.mutex_unlock(&s.mu)
		record_failure(s, 500, "could not save file")
		return false
	}
	handle := s.files[idx].handle
	temp_path := s.files[idx].temp_path
	final_path := s.files[idx].final_path
	random_name := s.files[idx].random_name
	sync.mutex_unlock(&s.mu)
	if handle == nil {
		opened, ok := open_rec(s, idx)
		if !ok {
			return false
		}
		handle = opened
	}
	if serr := os.sync(handle); serr != nil {
		_ = os.close(handle)
		sync.mutex_lock(&s.mu)
		s.files[idx].handle = nil
		sync.mutex_unlock(&s.mu)
		record_failure(s, 500, "could not save file")
		return false
	}
	if cerr := os.close(handle); cerr != nil {
		sync.mutex_lock(&s.mu)
		s.files[idx].handle = nil
		sync.mutex_unlock(&s.mu)
		record_failure(s, 500, "could not save file")
		return false
	}
	sync.mutex_lock(&s.mu)
	s.files[idx].handle = nil
	sync.mutex_unlock(&s.mu)
	for attempt in 0 ..< 8 {
		outcome := publish_file(s, idx, temp_path, final_path)
		if outcome == .Done {
			sync.mutex_lock(&s.mu)
			s.files[idx].linked = true
			s.files[idx].finished = true
			sync.mutex_unlock(&s.mu)
			return true
		}
		if outcome == .Exist && !random_name {
			record_failure(s, 409, "file already exists")
			return false
		}
		if outcome == .Failed {
			record_failure(s, 500, "could not save file")
			return false
		}
		if attempt == 7 {
			record_failure(s, 409, "file already exists")
			return false
		}
		new_name, nok := random_hex(s.alloc)
		if !nok {
			record_failure(s, 500, "could not save file")
			return false
		}
		new_path, jok := join_path(s.cfg.folder, new_name, s.alloc)
		if !jok {
			delete_texts(s.alloc, new_name)
			record_failure(s, 500, "could not save file")
			return false
		}
		sync.mutex_lock(&s.mu)
		old_name := s.files[idx].final_name
		old_path := s.files[idx].final_path
		s.files[idx].final_name = new_name
		s.files[idx].final_path = new_path
		final_path = new_path
		sync.mutex_unlock(&s.mu)
		delete_texts(s.alloc, old_name, old_path)
	}
	record_failure(s, 500, "could not save file")
	return false
}

// publish_file links a complete temporary file to its final name without overwriting.
// When hard links are refused it falls back to a rename without replacement; that
// rename is atomic, so readers never see a half written file under the final name.
@(private)
publish_file :: proc(s: ^Store, idx: int, temp_path, final_path: string) -> Publish_Result {
	lerr := os.link(temp_path, final_path)
	if lerr == nil {
		sync.mutex_lock(&s.mu)
		s.files[idx].linked = true
		sync.mutex_unlock(&s.mu)
		if rerr := os.remove(temp_path); rerr != nil {
			return .Failed
		}
		return .Done
	}
	if lerr == .Exist {
		return .Exist
	}
	outcome := rename_no_replace(temp_path, final_path, s.alloc)
	if outcome == .Done {
		sync.mutex_lock(&s.mu)
		s.files[idx].linked = true
		sync.mutex_unlock(&s.mu)
	}
	return outcome
}

// open_rec opens the temporary file of one record when the keeper first needs it.
@(private)
open_rec :: proc(s: ^Store, idx: int) -> (^os.File, bool) {
	sync.mutex_lock(&s.mu)
	if idx < 0 || idx >= len(s.files) {
		sync.mutex_unlock(&s.mu)
		record_failure(s, 500, "could not save file")
		return nil, false
	}
	if s.files[idx].handle != nil {
		handle := s.files[idx].handle
		sync.mutex_unlock(&s.mu)
		return handle, true
	}
	temp_path := s.files[idx].temp_path
	sync.mutex_unlock(&s.mu)
	for attempt in 0 ..< 8 {
		handle, err := os.open(temp_path, {.Write, .Create, .Excl}, os.Permissions_Default_File)
		if err == nil {
			sync.mutex_lock(&s.mu)
			s.files[idx].handle = handle
			sync.mutex_unlock(&s.mu)
			return handle, true
		}
		if attempt == 7 {
			break
		}
		new_path, ok := make_temp_path(s)
		if !ok {
			break
		}
		sync.mutex_lock(&s.mu)
		old_path := s.files[idx].temp_path
		s.files[idx].temp_path = new_path
		temp_path = new_path
		sync.mutex_unlock(&s.mu)
		delete_texts(s.alloc, old_path)
	}
	record_failure(s, 500, "could not save file")
	return nil, false
}

// cleanup_files closes and removes every temporary and linked file of this upload.
@(private)
cleanup_files :: proc(s: ^Store) {
	sync.mutex_lock(&s.mu)
	count := len(s.files)
	sync.mutex_unlock(&s.mu)
	for i in 0 ..< count {
		sync.mutex_lock(&s.mu)
		handle := s.files[i].handle
		temp_path := s.files[i].temp_path
		final_path := s.files[i].final_path
		linked := s.files[i].linked
		sync.mutex_unlock(&s.mu)
		if handle != nil {
			_ = os.close(handle)
			sync.mutex_lock(&s.mu)
			s.files[i].handle = nil
			sync.mutex_unlock(&s.mu)
		}
		if len(temp_path) > 0 {
			_ = os.remove(temp_path)
		}
		if linked && len(final_path) > 0 {
			_ = os.remove(final_path)
		}
	}
}
