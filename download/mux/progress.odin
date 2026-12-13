// Progress and cancel: the caller callback, what a mux reports when it
// is done, and the sink the readers and writers count bytes into.

package mux

// Progress is bytes processed of the expected total. The total can grow
// once the index pass knows the exact amount of media data.
Progress :: struct {
	done:  u64,
	total: u64,
}

// Progress_Callback_Proc is called with the caller context and the
// current progress; returning false cancels the operation.
Progress_Callback_Proc :: proc "contextless" (ctx: rawptr, progress: Progress) -> bool

// Progress_Callback is a plain callback value: a context pointer plus a
// contextless procedure. A zero callback never cancels. There are no
// closures capturing state; state travels through ctx.
Progress_Callback :: struct {
	ctx:  rawptr,
	call: Progress_Callback_Proc,
}

// Track_Report describes one written track.
Track_Report :: struct {
	kind:    Kind,
	// Sample entry / codec (avc1, hvc1, mp4a, ...); for MKV output the
	// Matroska CodecID (V_VP9, A_OPUS, ...). Borrowed string.
	codec:   string,
	samples: int,
	// Media duration in seconds.
	seconds: f64,
	// Delay of the track start in the output (empty edit), seconds.
	delay:   f64,
}

// Report is what was written. tracks is an owned dynamic array.
Report :: struct {
	size:   u64,
	tracks: [dynamic]Track_Report,
}

// free_report releases a Report (codec strings and the tracks array)
// allocated with the given allocator.
free_report :: proc(report: Report, allocator := context.allocator) {
	for track_report in report.tracks {
		if len(track_report.codec) > 0 {
			delete(track_report.codec, allocator)
		}
	}
	if cap(report.tracks) > 0 {
		delete(report.tracks)
	}
}

REPORT_STEP :: 1 << 20
INDEX_STEP :: 16 << 20

// Progress_Sink keeps the caller callback informed without calling it
// per sample: it reports every REPORT_STEP bytes via progress_sink_add,
// and on demand via progress_sink_report. A false return from the
// callback fails the reporting call with Mux_Error.Cancelled.
Progress_Sink :: struct {
	done:     u64,
	total:    u64,
	reported: u64,
	callback: Progress_Callback,
}

progress_sink_new :: proc(total: u64, callback: Progress_Callback) -> Progress_Sink {
	return Progress_Sink{total = total, callback = callback}
}

progress_sink_done :: proc(sink: ^Progress_Sink) -> u64 {
	return sink.done
}

progress_sink_set_total :: proc(sink: ^Progress_Sink, total: u64) {
	sink.total = max(total, sink.done)
}

progress_sink_report :: proc(sink: ^Progress_Sink) -> Error {
	sink.reported = sink.done
	total := max(sink.total, sink.done)
	if sink.callback.call != nil && !sink.callback.call(sink.callback.ctx, Progress{done = sink.done, total = total}) {
		return Mux_Error.Cancelled
	}
	return nil
}

// progress_sink_add counts n more bytes, reporting (and checking for
// cancel) once a full step has accumulated since the last report.
progress_sink_add :: proc(sink: ^Progress_Sink, count: u64) -> Error {
	sink.done = saturating_add_u64(sink.done, count)
	if sink.done - sink.reported >= REPORT_STEP {
		return progress_sink_report(sink)
	}
	return nil
}

is_cancelled :: proc(err: Error) -> bool {
	return err == Mux_Error.Cancelled
}

// Index_Position tracks an index pass read position, counting it into a
// sink as it moves and reporting every INDEX_STEP bytes.
Index_Position :: struct {
	sink:    ^Progress_Sink,
	counted: u64,
	next:    u64,
}

index_position_new :: proc(sink: ^Progress_Sink) -> Index_Position {
	return Index_Position{sink = sink, next = INDEX_STEP}
}

index_position_count :: proc(position: ^Index_Position, pos: u64) -> Error {
	if pos > position.counted {
		err := progress_sink_add(position.sink, pos - position.counted)
		if err != nil {
			return err
		}
		position.counted = pos
	}
	return nil
}

// index_position_at reports progress once the pass reaches pos.
index_position_at :: proc(position: ^Index_Position, pos: u64) -> Error {
	if pos < position.next {
		return nil
	}
	position.next = saturating_add_u64(pos, INDEX_STEP)
	if err := index_position_count(position, pos); err != nil {
		return err
	}
	return progress_sink_report(position.sink)
}

// index_position_finish counts the whole input once and reports.
index_position_finish :: proc(position: ^Index_Position, total_len: u64) -> Error {
	if err := index_position_count(position, total_len); err != nil {
		return err
	}
	return progress_sink_report(position.sink)
}