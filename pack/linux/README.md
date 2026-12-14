# onaz:pack/linux

Reusable, app-agnostic Linux package and installer builders built on
`onaz:pack`. Accepts any `pack.App_Info`, `pack.File_Entry` slice, and
`pack.Linux_Options` — zero hardcoded app names or URLs.

## Builders

| File | Output | Tool dependencies |
| --- | --- | --- |
| `deb.odin` | Debian/Ubuntu `.deb` (`dpkg -i`, `apt install ./pkg.deb`) | None (pure Odin `ar` + `tar` + `gzip`) |
| `pacman.odin` | Arch/CachyOS `.pkg.tar.zst` (`pacman -U`) | System `zstd` only |
| `rpm.odin` | Fedora/RHEL/openSUSE `.rpm` (`dnf`/`zypper`/`rpm`) | None (pure Odin v4 RPM + CPIO `newc` + `gzip`) |
| `tarball.odin` | Portable `.tar.zst` or `.tar.gz` | `zstd` for `.tar.zst`; none for `.tar.gz` |
| `run.odin` | Self-extracting `.run` (bundles custom setup exe or built-in POSIX user/system installer) | None (runtime needs `gzip` + `tar`) |
| `appimage.odin` | `.AppImage` from caller-supplied runtime + pure-Odin SquashFS v4 image (`pack/squashfs`) | None (caller passes type-2 runtime binary) |
| `script.odin` | Configurable online `install.sh` (custom download URL, distro auto-detect, SHA-256 verify, `--uninstall`) | None |

Every package builder also updates `<out_dir>/<manifest_file>`
(`linux-manifest.json` by default) atomically with file name, SHA-256,
size, version, architecture, and detected ELF glibc floor.
