# onaz:pack

Cross-platform, app-agnostic packaging core for Odin applications.
Builds deterministic archives, hashes, layouts, and manifests from
caller-supplied `App_Info`, `File_Entry`, and target options without
hardcoding any application name or external packager dependencies.

## Packages

| Package | Purpose |
| --- | --- |
| `onaz:pack` | Shared metadata structs, SHA-256/SHA-1/MD5 + deterministic 9-hex `build_id`, POSIX `ustar` tar writer, `ar` archive writer, SVR4 `newc` CPIO writer, gzip/zlib/raw-deflate (stdlib) + `zstd` wrapper, ELF `GLIBC_*` floor detector, Linux `/usr` layout builder, and manifest upserter. |
| [pack/squashfs](squashfs/) | Pure-Odin SquashFS v4.0 writer using `zlib` compression (`core:compress/deflate`), symlinks, executable modes, and 4 KiB padding. |
| [pack/linux](linux/) | Linux package builders: `.deb`, Arch `.pkg.tar.zst`, `.rpm` (v4), portable `.tar.zst`/`.tar.gz`, self-extracting `.run`, `.AppImage` (over `pack/squashfs` + caller runtime), and configurable online `install.sh`. |
| [pack/windows](windows/) | Pure-Odin Windows Installer (`.msi`) builder: `MS-CFB` v3 container, `MSZIP` cabinet, MSI database tables/string pool/catalogs, standard actions, built-in native dialogs, and optional `MsiEmbeddedUI` DLL embedding. |
| [pack/setup_ui](setup_ui/) | Customizable/preset Onaz graphical installer window (`run_window`) and embeddable frame widget tree (`wizard_build`) built on `onaz:ui` + `onaz:app`. |

## Quick example

```odin
import "onaz:pack"
import pack_linux "onaz:pack/linux"

info := pack.App_Info{
	name = "Example App",
	id = "example-app",
	version = "1.0.0",
	summary = "Fast cross-platform tool",
	maintainer = "Dev <dev@example.com>",
	homepage = "https://example.com",
	license = "MIT",
}
```
