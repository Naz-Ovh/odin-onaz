# onaz:pack/windows

Pure-Odin, app-agnostic Windows Installer (`.msi`) builder built on
`onaz:pack` (`MS-CFB` v3 container, `MS-CAB` v1.3 `MSZIP` cabinet, MSI
database streams/catalogs/string pool, standard installation actions,
and built-in UI dialogs with optional `MsiEmbeddedUI` DLL embedding).

Zero external WiX, MSI SDK, or COM dependencies: builds identical
deterministic Windows installers on Linux, Windows, and macOS hosts.

## Files

| File | Purpose |
| --- | --- |
| `spec.odin` | Public `Windows_Options`, `Feature_Spec`, `Registry_Entry`, `Property_KV` |
| `cfb.odin` | Compound File Binary (`MS-CFB` v3) writer (512B sectors, 64B mini-stream, BST dir) |
| `cab.odin` | `MS-CAB` v1.3 `MSZIP` writer using `pack.raw_deflate_compress` |
| `msi.odin` | MSI table serialization, string pool, encoded names, `\5SummaryInformation` |
| `helpers.odin` | MSI identifiers, 8.3 short names, SHA-1 v5 GUIDs, 1x1 white BMP, Windows FILETIME |
| `schema.odin` | Standard Windows Installer tables and column definitions |
| `tables.odin` | Properties, directories, components, features, files, shortcuts, registry, PATH |
| `actions.odin` | Custom actions, `InstallExecuteSequence`, `InstallUISequence`, `ActionText` |
| `dialogs.odin` | Parameterized native MSI setup dialogs (`Welcome`, `Maintenance`, `Progress`, `Exit`, etc.) |
| `builder.odin` | Public `build_msi` entry point (plus optional `windows-manifest.json` upsert) |
| `script_pwsh.odin` | Configurable PowerShell 7 online installer (`install.ps1`) with SHA-256 verification and uninstall |
