// Finishing a streaming conversion: last frames, tracks, moov,
// report, and file removal on discard.

package mux

import "core:os"

// ts_to_mp4_finish writes the last frames and the moov, removes the
// checkpoint and journal, and returns the conversion report. The
// converter is consumed either way; on error the checkpoint stays so
// it can resume.
ts_to_mp4_finish :: proc(conv: ^Ts_To_Mp4) -> (report: Report, warnings: Mux_Warnings, err: Error) {
	defer ts_to_mp4_release(conv)
	batch, berr := ts_stream_batch_new(conv.allocator)
	if berr != nil {
		return {}, warnings, berr
	}
	defer ts_stream_batch_free(&batch)
	finish_pes, finish_has, ferr := ts_pes_assembler_finish(&conv.state.video_pes)
	if ferr != nil {
		return {}, warnings, ferr
	}
	if finish_has {
		if verr := ts_stream_video_pes(conv, finish_pes, &batch); verr != nil {
			return {}, warnings, verr
		}
	}
	flush_at := len(batch.video)
	flush_frame, flush_has, ferr2 := ts_avc_flush(&conv.state.avc, &batch.video)
	if ferr2 != nil {
		return {}, warnings, ferr2
	}
	if flush_has {
		flush_entry := Ts_Vframe_At{frame = flush_frame, at = flush_at}
		if aerr := safe_append(&batch.vframes, flush_entry); aerr != nil {
			return {}, warnings, aerr
		}
	}
	audio_finish_pes, audio_finish_has, ferr3 := ts_pes_assembler_finish(&conv.state.audio_pes)
	if ferr3 != nil {
		return {}, warnings, ferr3
	}
	if audio_finish_has {
		aerr := ts_adts_frames_push(&conv.state.adts, audio_finish_pes.payload, audio_finish_pes.pts)
		destroy_pes(&audio_finish_pes, conv.allocator)
		if aerr != nil {
			return {}, warnings, aerr
		}
	}
	if derr := ts_stream_drain_audio(conv, true, &batch); derr != nil {
		return {}, warnings, derr
	}
	if werr := ts_stream_write_batch(conv, &batch); werr != nil {
		return {}, warnings, werr
	}
	finished_tracks, terr := ts_stream_tracks(conv, conv.allocator)
	if terr != nil {
		return {}, warnings, terr
	}
	defer free_tracks(finished_tracks, conv.allocator)
	chunks_value, cerr := ts_stream_chunks(finished_tracks[:], conv.allocator)
	if cerr != nil {
		return {}, warnings, cerr
	}
	defer destroy_dynamic(&chunks_value)
	edits, align_warnings, aerr := track_align(finished_tracks[:], conv.allocator)
	warnings = align_warnings
	if aerr != nil {
		return {}, warnings, aerr
	}
	defer destroy_dynamic(&edits)
	use_co64 := conv.state.end > u64(max(u32))
	moov_value, merr := build_mp4_moov(finished_tracks[:], chunks_value[:], TS_STREAM_DATA_START, edits[:], use_co64, conv.allocator)
	if merr != nil {
		return {}, warnings, merr
	}
	defer destroy_dynamic(&moov_value)
	mdat_len := conv.state.end - TS_STREAM_DATA_START
	header_value, herr := make([dynamic]byte, 0, 16, conv.allocator)
	if herr != nil {
		return {}, warnings, herr
	}
	defer destroy_dynamic(&header_value)
	if herr2 := mp4_mdat_header(&header_value, mdat_len); herr2 != nil {
		return {}, warnings, herr2
	}
	if werr := fmp4_write_at_exact(conv.file, header_value[:], MP4_FTYP_LEN); werr != nil {
		return {}, warnings, werr
	}
	if werr := fmp4_write_at_exact(conv.file, moov_value[:], conv.state.end); werr != nil {
		return {}, warnings, werr
	}
	total_size, add_ok := checked_add_u64(conv.state.end, u64(len(moov_value)))
	if !add_ok {
		return {}, warnings, Mux_Error.Overflow
	}
	if total_size > u64(max(i64)) {
		return {}, warnings, Mux_Error.Overflow
	}
	if terr2 := os.truncate(conv.file, i64(total_size)); terr2 != nil {
		return {}, warnings, terr2
	}
	if serr := os.sync(conv.file); serr != nil {
		return {}, warnings, serr
	}
	report_value := Report{size = total_size}
	report_tracks, rerr := make([dynamic]Track_Report, 0, len(finished_tracks), conv.allocator)
	if rerr != nil {
		return {}, warnings, rerr
	}
	report_value.tracks = report_tracks
	for finished_track, i in finished_tracks {
		codec_clone, cerr2 := ts_clone_text(finished_track.codec, conv.allocator)
		if cerr2 != nil {
			free_report(report_value, conv.allocator)
			return {}, warnings, cerr2
		}
		report_entry := Track_Report{
			kind = finished_track.kind,
			codec = codec_clone,
			samples = len(finished_track.samples),
			seconds = track_seconds(&finished_tracks[i]),
			delay = edits[i].empty_seconds,
		}
		if append_err := safe_append(&report_value.tracks, report_entry); append_err != nil {
			if len(codec_clone) > 0 {
				delete(codec_clone, conv.allocator)
			}
			free_report(report_value, conv.allocator)
			return {}, warnings, append_err
		}
	}
	// Success: close everything, then remove the side files.
	ckpt_path_value, kerr := ts_with_extension(conv.path, "ckpt", conv.allocator)
	journal_path_value, jerr := ts_with_extension(conv.path, "journal", conv.allocator)
	ts_to_mp4_release(conv)
	if kerr == nil {
		ts_remove_aside(ckpt_path_value)
		if len(ckpt_path_value) > 0 {
			delete(ckpt_path_value, conv.allocator)
		}
	}
	if jerr == nil {
		ts_remove_aside(journal_path_value)
		if len(journal_path_value) > 0 {
			delete(journal_path_value, conv.allocator)
		}
	}
	return report_value, warnings, nil
}

// ts_to_mp4_discard removes the output, checkpoint, and journal.
ts_to_mp4_discard :: proc(conv: ^Ts_To_Mp4) {
	alloc := conv.allocator
	ckpt_path_value, kerr := ts_with_extension(conv.path, "ckpt", alloc)
	journal_path_value, jerr := ts_with_extension(conv.path, "journal", alloc)
	output_path_value, oerr := strings_clone_view(conv.path, alloc)
	ts_to_mp4_release(conv)
	if kerr == nil {
		ts_remove_aside(ckpt_path_value)
		if len(ckpt_path_value) > 0 {
			delete(ckpt_path_value, alloc)
		}
	}
	if jerr == nil {
		ts_remove_aside(journal_path_value)
		if len(journal_path_value) > 0 {
			delete(journal_path_value, alloc)
		}
	}
	if oerr == nil {
		ts_remove_aside(output_path_value)
		if len(output_path_value) > 0 {
			delete(output_path_value, alloc)
		}
	}
}
