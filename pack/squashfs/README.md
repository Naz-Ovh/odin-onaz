# onaz:pack/squashfs

Pure-Odin SquashFS v4.0 writer using `zlib` compression via Odin's
standard `core:compress/deflate` (no `mksquashfs` tool required).

Produces standard little-endian SquashFS v4 images from `[]pack.Tree_Entry`
with automatic ancestor directory synthesis, 128 KiB data blocks,
8 KiB metadata blocks, symlinks, executable bits, and 4 KiB trailing
padding. Cross-compiles cleanly to Linux, Windows, and macOS.
