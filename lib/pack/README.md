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

// Option 1: load a compose-style pack.yml file
lc, _ := pack.load_yaml_file("pack.yml")
defer pack.loaded_config_destroy(&lc)

// Option 2: or construct pack.Config directly in Odin code
lrep, _ := pack.run_linux(&lc.config)
defer pack.run_report_destroy(&lrep)
wrep, _ := pack.run_windows(&lc.config)
defer pack.run_report_destroy(&wrep)
```

Three usage tiers (no lock-in):
1. **Compose-style `.yml`** (`pack.load_yaml_file` / `pack.load_yaml_bytes` backed by `onaz:encoding/yaml`).
2. **Unified `pack.Config` in code** (`run_linux`, `run_windows`, `run_bash`, `run_pwsh`).
3. **Individual lower-level builders** (`import "onaz:pack/linux"`, `"onaz:pack/windows"`, `"onaz:pack/squashfs"`, `"onaz:pack/core"`).

## Subpackages

| Package | Purpose |
| --- | --- |
| `onaz:pack` | Unified `Config` struct, YAML compose loader (`load_yaml_file`), file/folder/icon collector, `run_linux`, `run_windows`, `run_bash`, `run_pwsh`. |
| [pack/core](core/) | Low-level primitives: SHA-256/SHA-1/MD5, 9-hex `build_id`, POSIX `tar`/`ar`/`cpio`, compression, ELF glibc detection, `/usr` tree builder, and JSON manifests. |
| [pack/squashfs](squashfs/) | Pure-Odin SquashFS v4.0 writer using `zlib` compression (`core:compress/deflate`). |
| [pack/linux](linux/) | Direct Linux builders: `.deb`, `.rpm`, Arch `.pkg.tar.zst`, `.tar.zst`/`.tar.gz`, `.run`, `.AppImage`, and `install.sh`. |
| [pack/windows](windows/) | Direct Windows `.msi` builder (`MS-CFB` v3, `MSZIP` CAB, MSI tables, dialogs, optional `MsiEmbeddedUI`) + PowerShell 7 `install.ps1` + `windows-manifest.json`. |
| [pack/setup_ui](setup_ui/) | Customizable/preset Onaz graphical installer window (`run_window`) and embeddable wizard (`wizard_build`). |
