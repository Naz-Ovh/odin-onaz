# onaz:download/mux

The Odin port of the `fdm-mux` remuxer (phase 1 foundation, phase 2a
MP4 reading, phase 2b TS reading): streaming multi-file inputs,
bounds-checked big-endian and EBML parsing, ADTS and H.264 helpers,
the demuxed track model, container probing, Matroska codec extraction
from MP4 sample entries, progress reporting, dropped-data warnings,
the MP4/fMP4 index pass, and MPEG-TS packet/PES parsing with the
index pass, raw ADTS reader, and copy-pass frame cursor, the Matroska/MP4 writers, subtitles, the in-place
pair planners, and the top-level mux glue. See
`docs/code/packages-mux.md` for the plan.

No whole input file is ever loaded: readers take a bounded caller
buffer, and every length, offset and size read from a file is checked
arithmetic with a clean error on malformed input, never a panic.

Import it as `import "onaz:download/mux"` with `-collection:onaz=<repo>/packages`.

## Example

```odin
import "onaz:download/mux"

input, err := mux.input_file("video.mp4")
if err != nil {
    return err
}
defer mux.input_free(input)
format, perr := mux.probe_input(input)
if perr != nil {
    return perr
}
reader, rerr := mux.concat_reader_open(input)
if rerr != nil {
    return rerr
}
defer mux.concat_reader_close(&reader)
```

## Error model

Most fallible procedures return the package `Error` union
(`Mux_Error`, `os.Error`, `runtime.Allocator_Error`); `Mux_Error.None`
is the nil error. Parsers that can simply fail return `ok` booleans
(`adts_parse`, `ebml_vint`, `id3_len`, ...).

## API by module

- `io.odin` — `Input{parts}` (zero value = empty input) with
  `input_file`, `input_concat`, `input_free`, `input_len`,
  `input_is_empty`, `input_name`; `Concat_Reader` over cached part
  offsets with `concat_reader_read` (bounded caller buffer),
  `concat_reader_read_exact`, `concat_reader_seek`,
  `concat_reader_seek_to`, `concat_reader_close`. Checked
  `index_from_u64`/`fit_u16`/`fit_u32_from_u64` conversions and
  saturating/checked add helpers.
- `buf.odin` — `Buf` bounds-checked big-endian slice reader
  (`buf_take`, `buf_u16`/`u32`/`u64`/`i32`/`i64`, `buf_full`,
  `buf_boxes`); box writers `box_begin`/`box_begin_full`/`box_end`
  plus `put_u8`/`put_u16_be`/`put_u24_be`/`put_u32_be`/`put_u64_be`/
  `put_i32_be`/`put_i64_be`/`put_count` appending to a caller-made
  dynamic buffer; `fourcc_string`.
- `ebml.odin` — all Matroska element ID constants; `ebml_vint`,
  `ebml_element_id`, `Element` + `ebml_children`/`ebml_find`,
  `ebml_uint`/`ebml_int`/`ebml_float`/`ebml_string_view`/`ebml_string`;
  streaming `Ebml_Stream` with `ebml_stream_header`,
  `ebml_stream_read_vec`, `ebml_stream_seek`; writers `ebml_put_id`,
  `ebml_put_size`, `ebml_put_uint`, `ebml_put_uint8`, `ebml_put_int`,
  `ebml_put_float`, `ebml_put_string`, `ebml_binary`,
  `ebml_element_len`. Build a master element by filling an inner
  buffer and calling `ebml_binary` with it.
- `aac.odin` — `Adts` + `adts_parse`, `adts_sample_rate`,
  `adts_samples`, `adts_audio_specific_config`, `mp4a_entry` (owned
  dynamic buffer), `id3_len`, `id3_timestamp`, `aac_resync`,
  `aac_check_supported`, `make_adts_frame` (test helper kept public
  for probe tests of later phases).
- `h264.odin` — `Nal_Cursor`/`nal_next`, `first_start_code`,
  `nal_type`, `avcc_size`, `to_avcc`, `unescape`, `sample_entry`.
- `h264_sps.odin` — `Bits` MSB-first reader with
  `bits_bit`/`bits_bits`/`bits_byte`/`bits_ue`/`bits_se`; `Sps`/`Sar`
  + `parse_sps`.
- `track.odin` — `Kind`, `Sample`, `Source`, `Timing`, `Track`
  (tracks from mp4read own `samples`, `stsd`, and `codec`),
  `track_media_duration`, `track_data_size`, `track_seconds`,
  `track_presentation_end`, `track_first_pts`, and `track_align`
  returning owned `[dynamic]Align_Edit`.
- `mp4read.odin`, `mp4_moov.odin`, `mp4_stbl.odin`, `mp4_moof.odin` —
  the MP4/fMP4 index pass: `mp4_read(input, index)` walks top-level
  boxes (bounded 64-bit sizes read, `moov`/`moof` bodies capped at
  256 MiB, a truncated last box keeps complete tracks, a repeated
  `moov` is ignored, `moof` before `moov` is an error) and returns
  owned `[dynamic]Track`s freed with `free_tracks`. Progressive
  sample tables (`stsz`/`stz2`, `stts`, `ctts`, `stss`, `stsc`,
  `stco`/`co64`, `elst`) and fragments (`trex` defaults, `tfhd`,
  `tfdt` gaps up to 10 s stretched into the previous sample, `trun`)
  are checked against their parent boxes and the file size; samples
  past the end of a truncated file are dropped (counted in the
  returned `Mux_Warnings`), `encv`/`enca` are
  protected-content errors, and counts that disagree follow the Rust
  semantics (durations repeated/capped, sync entries out of range
  ignored, chunk coverage shorter than `stsz` yields fewer samples).
- `ts_packets.odin` — `TS_PACKET`, `Ts_Packets` sequential reader with
  sync resynchronisation (`ts_packets_next`; partial last packet
  dropped), `ts_section`, `ts_parse_pat`, `ts_parse_pmt`,
  `ts_probe_program`, `Ts_Program`/`free_ts_program`,
  `ts_is_video`/`ts_is_audio`.
- `ts_pes.odin` — `Ts_Pes` + `ts_parse_pes`, `Ts_Pes_Assembler`,
  `Ts_Unwrap` (33-bit monotonic), `Ts_Avc_Frames` (`ts_avc_push`/
  `ts_avc_flush`, SPS/PPS collection), `Ts_Adts_Frames`
  (`ts_adts_frames_push`/`ts_adts_next`, ID3 handling).
- `ts_index.odin` — `ts_read_with` TS index pass (H.264 + AAC tracks,
  optional `Index_Position` reporting; returns tracks owned like
  mp4read plus `Mux_Warnings`, zero from the TS core today),
  `ts_choose_streams`, table builders.
- `ts_adts.odin` — `ts_read_adts` raw ADTS index pass (frames in
  place, ID3 timestamps anchor the track when present).
- `ts_cursor.odin` — `Ts_Frame_Cursor` copy-pass frame source
  (`ts_frame_cursor_next` appends one frame to the caller buffer).
- `paced.odin` — `Paced_Writer`: bounded 1 MiB buffer plus a worker
  thread syncing the file every 64 MiB through a one-job bounded queue
  (mutex only around queue state, never held across disk I/O);
  `paced_write`, `paced_finish` (file stays open for patching),
  `paced_abort`.
- `mp4write.odin`, `mp4write_moov.odin`, `mp4write_stbl.odin` —
  non-fragmented MP4 output: chunk plan (IDM order or interleaved),
  `mp4_write` copy pass with `Mp4_Sample_Reader` (direct seeks or TS
  frame cursor with size check), IDM layout or faststart, and the
  `moov` builder. Returns file size plus `Mux_Warnings`.
- `fmp4_index.odin` — `fmp4_read_head` returning the `Fmp4_Head`
  union (`Fmp4_Indexed` / `Fmp4_More` / `Fmp4_Unindexed`) with owned
  ftyp/moov copies and the sidx fragment list.
- `fmp4_plan.odin`, `fmp4_moov.odin` — `fmp4_plan_pair` planned layout
  (`Fmp4_Layout` head/tail bytes and per-track `Fmp4_Place` lists):
  merged moov with tracks 1/2, sidx over the video, mfra.
- `fmp4_patch.odin` — `fmp4_patch_fragment` retargets a copied
  fragment's tfhd track id/base offset and mfhd sequence numbers in
  place on an open file.
- `fmp4_progressive.odin` — `fmp4_to_progressive` rewrites a filled
  planned file in place as a regular MP4 (free + one mdat + moov,
  fragments unmoved) and returns its size plus warnings.
- `ts_stream.odin`, `ts_stream_feed.odin`, `ts_stream_finish.odin`,
  `ts_checkpoint.odin`, `ts_journal.odin` — the streaming TS-to-MP4
  converter (`ts_to_mp4_open`/`push`/`finish`/`discard`/`close`):
  segments fed in order write straight into the output mdat, with a
  checkpoint + frame journal after every segment for resume
  (`Converter_Restarted` warning when a damaged checkpoint restarts
  fresh) and a moov-only finish returning a `Report`.
- `tsmux.odin`, `tsmux_audio.odin` — IDM's jts TS muxer: video packets
  pass through with regenerated PAT/PMT, audio (TS PES groups with PID
  rewrite, or raw ADTS packetised with stuffing) interleaved by PES
  time; `ts_mux` returns a `Report`.
- `mkv_types.odin`, `mkv_entry.odin`, `mkv_read.odin` — Matroska/WebM
  index pass: `mkv_read`/`mkv_read_with` walk elements flat (unknown-
  size Segment/Cluster entered, repeated init segments work), parse
  TrackEntry (encryption refused, uncopied children dropped), and
  read SimpleBlock/BlockGroup headers with lacing and extras into
  owned `Mkv_Track`s (`mkv_track_of` for the pair planner).
- `mkv_from_track.odin` — `mkv_from_track` completes the codec
  extraction: MP4/TS/ADTS track to `Mkv_Track` (times to ns, entry
  built from the extracted codec).
- `mkvwrite_clusters.odin`, `mkvwrite_write.odin` — Matroska output:
  placement (`mkv_place`, warnings returned), `mkv_write` with
  regenerated SeekHead/Info/Tracks, time-interleaved clusters
  (SimpleBlock/BlockGroup with lacing kept), Cues, and patched
  Segment size.
- `mux.odin` — the top-level muxers: `mux_mp4`/`mux_mp4_with`
  (MP4/fMP4, TS and ADTS inputs, separate audio optional), `mux_mkv`
  and `mux_mkv_with` (plus subtitle tracks), and `mux_ts`, all
  removing partial output on error.
- `subtitle_lang.odin`, `subtitle_text.odin`, `subtitle_cue.odin`,
  `subtitle_parse.odin`, `subtitle_srt.odin`, `subtitle_track.odin` —
  subtitle parsing ported from fdm-subs: `subs_parse` (WebVTT/SRT by
  first line), `subs_parse_vtt`/`subs_parse_srt`, cue tidy/shift and
  the non-overlapping `subs_segments` timeline, markup/entity
  cleaning, ISO 639-2/T+B language codes, and `Subtitle_Track`.
- `subtitle_mp4.odin`, `subtitle_mp4_trak.odin` — `mux_add_subtitles`:
  tx3g text tracks appended to a finished MP4 crash-safely (new moov
  written and synced before the old one is renamed free).
- `subtitle_mkv.odin` — S_TEXT/UTF8 writer tracks (`subs_mkv_tracks`)
  and pair-plan text clusters (`subs_mkv_blocks`/`subs_mkv_clusters`).
- `mkvplan_index.odin` — `mkvplan_read_head`: a WebM head's one track
  and cue spans (`Mkvplan_Indexed`/`Mkvplan_More`/`Mkvplan_Unindexed`).
- `mkvplan_plan.odin`, `mkvplan_plan_cues.odin` — `mkvplan_plan_pair`
  and `mkvplan_plan_pair_with`: the planned Matroska head (SeekHead
  patched in place, Segment size, Cues) and per-span `Fmp4_Place`s,
  with subtitle clusters placed among the copied spans by time.
- `mkvplan_patch.odin` — `mkvplan_patch_span`: rewrites a copied
  span's block track numbers in place on an open file.
- `probe.odin` — `Format` (`Mp4`, `MpegTs`, `Adts`, `Matroska`,
  `Unknown`), `probe_input`, `sniff_format`.
- `mkvcodec.odin` — `Codec` + `codec_destroy`, `codec_language`,
  `codec_from_track_stsd` (MP4 sample entry to CodecID/CodecPrivate
  plus Video/Audio params), `parse_esds`, `opus_head`.
  Track to MkvTrack conversion is in `mkv_from_track.odin`.
- `progress.odin` — `Progress`, `Progress_Callback` (context pointer
  plus a contextless procedure; the zero value never cancels),
  `Progress_Sink` (`progress_sink_new`/`add`/`report`/`set_total`),
  `Index_Position` (`index_position_new`/`at`/`finish`),
  `REPORT_STEP`/`INDEX_STEP`, `is_cancelled`, `Report`/`TrackReport`.

## Differences from the Rust original

- No traits, iterators or closures: `nal_units` is the explicit
  `Nal_Cursor`, `bx`/`full`/`master` closures are
  `box_begin`/`box_end` and inner-buffer-plus-`ebml_binary`, and the
  progress callback is a plain `{ctx, call}` value.
- `Concat_Reader` reads with `os.read_at` into caller buffers instead
  of a buffered reader over a seekable concat stream; behaviour (reads
  and seeks across parts, including empty parts) is the same.
- `Paced` uses one long-lived sync worker with a one-job bounded queue
  instead of Rust's thread-per-push spawn; the mutex is never held
  across disk I/O and at most one sync is ever outstanding.
- `track_align` returns the Rust unrelated-clocks warning as
  `Mux_Warnings.Unrelated_Clocks` instead of logging it.
- `warnings.odin` — `Mux_Warnings` bounded per-kind counts
  (`Samples_Past_End`, `Table_Truncated`, `Truncated_Box`,
  `Unrelated_Clocks`) returned by `mp4_read` and `track_align`
  wherever the Rust original warned while dropping or truncating
  data; packages never log.
- Timeline duration sums and presentation times saturate (only
  timestamps are affected); byte sizes and offsets (`track_data_size`,
  `avcc_size`, EBML element lengths and stream positions) use checked
  arithmetic and return errors instead.
- `ebml_string` returns the element bytes up to the first NUL (a clone)
  instead of a lossy UTF-8 conversion; Matroska text is ASCII here.