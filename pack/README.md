# onaz:pack

Batteries-included, single-config cross-platform packager for Odin
applications. Describe your app, files/folders, icons, Linux/Windows
options, and online install scripts in one `pack.Config` value, then
run `run_linux(&cfg)`, `run_windows(&cfg)`, `run_bash(&cfg)`, or
`run_pwsh(&cfg)`.

The packager reads binaries, walks folders, computes deterministic build
IDs, builds archives/installers, and updates JSON release manifests
automatically.

## Quick example

```odin
import "onaz:pack"

cfg := pack.Config{
	name = "Example App",
	id = "example-app",
	version_file = "scripts/version/VERSION",
	author = "Example Org",
	maintainer = "Dev <dev@example.com>",
	homepage = "https://example.com",
	icons = { svg_path = "assets/icon.svg", ico_path = "assets/icon.ico" },
	additional_dirs = {{ src_dir = "assets/themes", dest_prefix = "themes" }},
	linux = { bin_dir = "build", binaries = {{ rel_path = "example-app" }} },
	windows = { upgrade_code = "{...}", bin_dir = "build", binaries = {{ rel_path = "example-app.exe" }} },
	script = {
		bash = { download_base_url = "https://dl.example.com/latest" },
		pwsh = { download_base_url = "https://dl.example.com/latest" },
	},
}

lrep, _ := pack.run_linux(&cfg)
wrep, _ := pack.run_windows(&cfg)
```

## Subpackages

| Package | Purpose |
| --- | --- |
| `onaz:pack` | Unified `Config` struct, file/folder/icon/version collector, `run_linux`, `run_windows`, `run_bash`, and `run_pwsh`. |
| [pack/core](core/) | Low-level primitives: SHA-256/SHA-1/MD5, 9-hex `build_id`, POSIX `tar`/`ar`/`cpio`, compression, ELF glibc detection, `/usr` tree builder, and JSON manifests. |
| [pack/squashfs](squashfs/) | Pure-Odin SquashFS v4.0 writer using `zlib` compression (`core:compress/deflate`). |
| [pack/linux](linux/) | Direct Linux builders: `.deb`, `.rpm`, Arch `.pkg.tar.zst`, `.tar.zst`/`.tar.gz`, `.run`, `.AppImage`, and `install.sh`. |
| [pack/windows](windows/) | Direct Windows `.msi` builder (`MS-CFB` v3, `MSZIP` CAB, MSI tables, dialogs, optional `MsiEmbeddedUI`) + PowerShell 7 `install.ps1` + `windows-manifest.json`. |
| [pack/setup_ui](setup_ui/) | Customizable/preset Onaz graphical installer window (`run_window`) and embeddable wizard (`wizard_build`). |
