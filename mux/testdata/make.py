"""Makes the test inputs of fdm-mux (needs ffmpeg): DASH files for fmp4 and mkvplan, TS segments for the stream converter.

Run `python3 make.py` in this folder. Both files look like YouTube's separate
formats: ftyp, moov with mvex, one sidx, then moof + mdat fragments (video 2 s,
audio 3 s, so the planned output interleaves them unevenly).
"""
import subprocess

COMMON = ["ffmpeg", "-v", "error", "-y", "-f", "lavfi"]
FRAGMENTED = ["-f", "mp4", "-movflags", "+dash+global_sidx", "-fflags", "+bitexact"]

subprocess.run(
    COMMON
    + ["-i", "testsrc=size=32x32:rate=5", "-t", "7", "-c:v", "libx264", "-preset", "ultrafast",
       "-g", "10", "-pix_fmt", "yuv420p", "-an", "-frag_duration", "2000000"]
    + FRAGMENTED + ["video.mp4"],
    check=True,
)
subprocess.run(
    COMMON
    + ["-i", "sine=frequency=440:sample_rate=8000", "-t", "7", "-c:a", "aac", "-b:a", "16k",
       "-frag_duration", "3000000"]
    + FRAGMENTED + ["audio.m4a"],
    check=True,
)

# An HLS stream: H.264 + AAC in MPEG-TS, four 2-second segments (the
# streaming TS -> MP4 converter's input).
subprocess.run(
    ["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=32x32:rate=5",
     "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=8000", "-t", "8",
     "-c:v", "libx264", "-preset", "ultrafast", "-g", "10", "-pix_fmt", "yuv420p",
     "-c:a", "aac", "-b:a", "16k", "-fflags", "+bitexact", "-f", "hls", "-hls_time", "2",
     "-hls_list_size", "0", "-hls_segment_filename", "stream%d.ts", "stream.m3u8"],
    check=True,
)

# YouTube's WebM formats (VP9 + Opus): one track each, Cues before the first
# Cluster (WebM DASH), video clusters of 2 s, audio of 3 s (mkvplan's input).
WEBM = ["-f", "webm", "-dash", "1", "-cues_to_front", "1", "-fflags", "+bitexact"]
subprocess.run(
    COMMON
    + ["-i", "testsrc=size=32x32:rate=5", "-t", "7", "-c:v", "libvpx-vp9", "-b:v", "20k",
       "-g", "10", "-keyint_min", "10", "-cluster_time_limit", "2000", "-an"]
    + WEBM + ["video.webm"],
    check=True,
)
subprocess.run(
    COMMON
    + ["-i", "sine=frequency=440:sample_rate=48000", "-t", "7", "-c:a", "libopus", "-b:a", "16k",
       "-cluster_time_limit", "3000"]
    + WEBM + ["audio.webm"],
    check=True,
)
