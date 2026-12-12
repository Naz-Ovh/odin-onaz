# testdata/

ffmpeg-made fixtures for the mux tests, copied from the Rust crate
`crates/fdm-mux/testdata/` (the Rust crates are being deleted as the
Odin port replaces them; these files must survive here).

| file | made by `make.py` from |
| --- | --- |
| `video.mp4` | lavfi testsrc 32x32@5fps, 7 s, libx264, DASH fragmented MP4 (`+dash+global_sidx`, 2 s fragments) |
| `audio.m4a` | lavfi sine 440 Hz 8 kHz, 7 s, AAC 16k, DASH fragmented MP4 (3 s fragments) |
| `stream0.ts`..`stream3.ts` | the same testsrc + sine, H.264/AAC MPEG-TS via the HLS muxer, 2 s segments, 8 s total |
| `sample.vtt` | Hand-written (not ffmpeg): two English cues for the subtitle fixture test |
| `video.webm` | lavfi testsrc, VP9 20k, WebM DASH with cues to front (2 s clusters) |
| `audio.webm` | lavfi sine 440 Hz 48 kHz, Opus 16k, WebM DASH with cues to front (3 s clusters) |

Regenerate with `make.py` in this folder (needs ffmpeg with libx264,
libvpx-vp9, aac and libopus encoders):

```
python3 make.py
```