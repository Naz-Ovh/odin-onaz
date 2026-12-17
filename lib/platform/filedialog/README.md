# onaz:platform/filedialog — native file & folder pickers

Folder pick, open file(s) with name filters, and save-as with a
suggested name, behind one handle/result pair that never owns the
caller's event loop. Import as `import fd "onaz:platform/filedialog"`
with `-collection:onaz=.` (from the onaz root).

## Use

```odin
import fd "onaz:platform/filedialog"
import plat "onaz:platform"

d: fd.Dialogs
fd.dialogs_init(&d, p)            // p may be nil; see "Waking the loop"
defer fd.dialogs_destroy(&d)

h, err := fd.dialogs_start(&d, {
    kind = .Open_Folder,
    title = "Downloads folder",
    start_folder = "/home/u/Downloads",
})
// ... event loop ...
if fd.dialogs_poll(&d) > 0 {
    res, ok := fd.dialogs_take(&d, h)
    defer fd.result_destroy(&res)
    if ok && res.status == .Picked {
        // res.paths[0] is an owned filesystem path
    }
    // res.status == .Cancelled is the user cancelling: not an error.
}
```

`fd.dialogs_wait(&d, h, timeout_ms)` is the blocking convenience
for hosts without a loop (it blocks in the OS wait). `fd.dialogs_cancel`
asks the OS to close a Linux portal dialog. Filters are
`fd.Filter{label, extensions}`; extensions accept `"zip"`, `".zip"`,
`"*.zip"` or `"*`.

## Waking the loop

Bind a `^plat.Platform` in `dialogs_init` and the result wakes
the normal `plat.wait_events` batch — no thread, no polling:

- **Linux**: the portal D-Bus socket registers with
  `plat.external_wait_register` under `fd.EXTERNAL_TOKEN`; the
  portal `Response` signal arrives as
  `plat.External_Ready{token == fd.EXTERNAL_TOKEN}`. Drain with
  `dialogs_poll`.
- **Windows**: the dialog runs on a dedicated STA worker thread;
  completion calls `plat.wake`, arriving as `plat.Wake`. Drain
  with `dialogs_poll`.
- **macOS**: panels are modal, so `dialogs_start` itself runs the
  panel (on the main thread) and returns with the handle already
  complete; `dialogs_poll` just counts it done.

With a nil Platform, `dialogs_wait` / `dialogs_poll` still work.

## Ownership & errors

Result paths and error text are cloned with the Dialogs allocator
and owned by the `Result` until `result_destroy`. The `Request`
is borrowed for the `dialogs_start` call only. Fallible procs
return `(value, fd.Error)` (`fd.Dialog_Error` wrapped with
platform/allocator errors); a cancelled pick is
`Result.status == .Cancelled`, never an error. The Dialogs
allocator must be thread-safe on Windows (the heap default is).

## Parenting

onaz:platform exposes no native-window accessor (`Window_Handle`
is opaque), so a bare `Request.window` cannot be resolved to a
native parent here. Pass `Request.parent_native` (HWND as
uintptr on Windows) or `Request.parent_portal` (xdg portal parent
handle string on Linux) when caller native code has one; empty
means an unparented dialog everywhere, which the OS centring
rules handle.

## OS mapping

- **Linux** (`portal_linux.odin`, `portal.odin`): xdg-desktop-portal
  `org.freedesktop.portal.FileChooser` over onaz
  `platform/linux/dbus` — `OpenFile` (with `directory=true` for
  folders, `multiple`, `filters a(sas)`, `current_folder` uri
  bytes) and `SaveFile` (`current_name`). The call is sent
  async: the method reply carries the request handle and the
  answer arrives as the
  `org.freedesktop.portal.Request` `Response` signal
  (0 picked / 1 cancelled / 2 ended). URI decode (`uri.odin`) is
  strict: `file://` only, empty/localhost host, percent-decoded,
  UTF-8 validated.
- **Windows** (`dialog_windows.odin`): `IFileOpenDialog` /
  `IFileSaveDialog` from core:sys/windows vtables via
  `CoCreateInstance` (CLSID/IID parsed with `CLSIDFromString`),
  `FOS_PICKFOLDERS|FOS_FORCEFILESYSTEM` for folders,
  `FOS_ALLOWMULTISELECT`, `FOS_FILEMUSTEXIST`,
  `FOS_OVERWRITEPROMPT`, filter specs via `SetFileTypes`,
  start folder via `SHCreateItemFromParsingName`, paths via
  `IShellItem.GetDisplayName(SIGDN_FILESYSPATH)`. ERROR_CANCELLED
  from `Show` is `.Cancelled`. Worker thread is STA
  (`CoInitializeEx` apartment-threaded); only the UI thread
  thread destroys finished `core:thread` handles.
- **macOS** (`dialog_darwin.odin`): `NSOpenPanel` /
  `NSSavePanel` from vendor:darwin/AppKit, extensions to
  `UTType` via the objc runtime (`setAllowedContentTypes`),
  modal run. Compile-checked in CI (`-target:darwin_arm64`);
  see the owner runbook below.
- **Other OSes**: stub, every start is `Unsupported`.

## Tests

`odin test platform/filedialog -collection:onaz=.` covers the
pure parts on any OS: request validation, extension/filter
mapping, `file://` URI decode/encode round-trips, UTF-16
encoding, portal option encoding/decoding (real dbus wire
round-trip), portal response decoding, and result ownership
under the tracking allocator.

## Live check (Linux)

A tiny program (kept outside the package, recreate as needed):

```odin
package main
import "core:fmt"
import fd "onaz:platform/filedialog"
main :: proc() {
    d: fd.Dialogs
    fd.dialogs_init(&d, nil)
    defer fd.dialogs_destroy(&d)
    h, err := fd.dialogs_start(&d, {kind = .Open_Folder, title = "Pick a folder"})
    if err != nil { fmt.println("start failed:", err); return }
    fmt.println("waiting for portal...")
    res, ok := fd.dialogs_wait(&d, h, -1)
    defer fd.result_destroy(&res)
    fmt.println("ok:", ok, "status:", res.status, "paths:", res.paths)
}
```

Run `odin run <dir> -collection:onaz=<onaz>` on a desktop with
xdg-desktop-portal; pick a folder or cancel (Esc). With no portal
bus the start reports `Bus_Failed`.

## Owner runbook — Windows

1. `odin check platform/filedialog -collection:onaz=. -target:windows_amd64`
   (plus the gate) must pass.
2. Build a small host like the live check above (or wire FDM's
   Browse... buttons once integrated) and run on Windows:
   folder pick shows a folder-only tree (`FOS_PICKFOLDERS`);
   open-file with two filters shows both filter entries and
   `.txt` restriction; multi-select returns every path;
   save-as prefills the suggested name, prompts on overwrite,
   and adds the filter extension when the user types none.
3. Cancel (Esc / window X) prints `Cancelled` with no error;
   confirm the app's own window loop stayed responsive after
   `dialogs_start` returned (the dialog is on a worker thread)
   and a `plat.Wake` arrived on completion.
4. Confirm paths use backslashes and round-trip non-ASCII names.

## Owner runbook — macOS

1. `odin check platform/filedialog -collection:onaz=. -target:darwin_arm64`
   must pass (compile-check gate).
2. On a Mac, run the live-check host on the main thread:
   folder pick (canChooseDirectories, files greyed out),
   open-file honours the UTType filters, save-as prefills
   `suggested_name` and starts in `start_folder`.
3. Cancel returns `Cancelled`; confirm no panel leaks on
   repeated picks and paths are UTF-8.

## Differences from IDM / notes

- No IDM-specific behaviour is reproduced; this is the shared
  library piece FDM's Browse... buttons and its
  `Svc_Pick_File -> Ui_Picked_File` flow will call later.
- Windows/macOS parenting needs a native handle the caller
  already has; see "Parenting".
