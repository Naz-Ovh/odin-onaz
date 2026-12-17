# onaz:pack/core

Low-level, reusable packaging primitives used by `onaz:pack` and its
target subpackages (`pack/linux`, `pack/squashfs`, `pack/windows`).

Includes:
- Core identity, payload, and result types (`App_Info`, `File_Entry`, `Tree_Entry`, `Build_Result`, `Error`).
- Deterministic SHA-256 / SHA-1 / MD5 helpers and 9-hex `build_id`.
- Archive writers: POSIX `ustar` tar, `ar` (`!<arch>`), SVR4 `newc` CPIO.
- Compression: gzip, zlib, raw DEFLATE (via `core:compress/deflate`), plus deterministic `zstd -19 -T1` wrapper.
- ELF `GLIBC_*` minimum version scanner, `/usr` layout builder, atomic file writer, and 2-space JSON manifest upserter.
