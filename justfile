# Onaz playground launcher (packages/onaz/playground).
# Run from packages/onaz:  just playground [component]
# and:  just playground --snapshot /tmp/shot.ppm button
# Only -collection:onaz=. is used; nothing from the FDM root.
#
# just check / just test scope (exact, deliberately narrow):
#   check: playground, playground/host, playground/inspector,
#          gfx/canvas, ui, ui/theme, ui/overlay, ui/tooltip, ui/toast, ui/dialog, ui/color_picker, gfx/text
#   test:  playground, playground/host, playground/inspector,
#          gfx/canvas, ui, ui/theme, ui/overlay, ui/tooltip, ui/toast, ui/dialog, ui/color_picker, gfx/text
#          (each in its own directory)
# Host-internal packages (platform, platform/linux/wayland, platform/linux/xkb) are type-checked
# transitively through playground/host, but their own test suites
# are not run here; the FDM root gate covers every package.

# PowerShell 7.4+ required on Windows: -CommandWithArgs is what
# makes just positional arguments reach recipes at all (upstream
# just docs); plain -Command does not deliver them to $args.
set windows-shell := ["pwsh", "-NoLogo", "-NoProfile", "-CommandWithArgs"]

exe_suffix := if os() == "windows" { ".exe" } else { "" }
bin := "onaz-playground" + exe_suffix
vet := "-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"

# List recipes
default:
    @just --list --unsorted

# [positional-arguments] forwards argv literally as $@ (Unix).
# On Windows, -CommandWithArgs puts the recipe name plus args in
# $args, so the recipe below drops $args[0] and splats the rest:
# elements are data, never evaluated as code, on both shells.
# (Embedded double quotes cannot occur in Windows file names.)
# Build and run the playground (default component: button)
[linux]
[positional-arguments]
playground *args: build-playground
    ./{{ bin }} "$@"

[macos]
[positional-arguments]
playground *args: build-playground
    ./{{ bin }} "$@"

[windows]
[positional-arguments]
playground *args: build-playground
    $pgArgs = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)]) } else { @() }; ./{{ bin }} @pgArgs

# Build the playground executable into packages/onaz/
build-playground:
    odin build playground -collection:onaz=. -thread-count:6 -out:{{ bin }}

# Type-check the playground and its named libraries (host OS only)
check:
    odin check playground -collection:onaz=. {{ vet }}
    odin check playground/host -collection:onaz=. -no-entry-point {{ vet }}
    odin check playground/inspector -collection:onaz=. -no-entry-point {{ vet }}
    odin check gfx/canvas -collection:onaz=. -no-entry-point {{ vet }}
    odin check ui -collection:onaz=. -no-entry-point {{ vet }}
    odin check ui/theme -collection:onaz=. -no-entry-point {{ vet }}
    odin check ui/overlay -collection:onaz=. -no-entry-point {{ vet }}
    odin check ui/tooltip -collection:onaz=. -no-entry-point {{ vet }}
    odin check ui/toast -collection:onaz=. -no-entry-point {{ vet }}
    odin check ui/dialog -collection:onaz=. -no-entry-point {{ vet }}
    odin check ui/color_picker -collection:onaz=. -no-entry-point {{ vet }}
    odin check gfx/text -collection:onaz=. -no-entry-point {{ vet }}

# Type-check the playground for Linux, Windows and macOS
check-cross:
    odin check playground -collection:onaz=. -target:linux_amd64 {{ vet }}
    odin check playground -collection:onaz=. -target:windows_amd64 {{ vet }}
    odin check playground -collection:onaz=. -target:darwin_amd64 {{ vet }}

# Run the launcher tests plus the named library tests. No `cd`:
# each package is named from the justfile dir with the onaz
# collection rooted there, so the recipe reads the same under
# pwsh on Windows and sh on Linux/macOS.
test:
    odin test playground -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test playground/host -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test playground/inspector -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test gfx/canvas -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test ui -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test ui/theme -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test ui/overlay -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test ui/tooltip -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test ui/toast -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test ui/dialog -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test ui/color_picker -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6
    odin test gfx/text -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -thread-count:6

# Build the QuickJS-ng static archive for this OS (js/README.md).
# On Windows this runs build_lib.ps1 (cl or clang-cl + /MD /O2);
# on Linux/macOS it runs build_lib.sh (cc). Set ONAZ_QUICKJS_NG_DIR to the
# pinned quickjs-ng 0.17.0 checkout if vendor/quickjs-ng-0.17.0 is absent.
[windows]
js-lib:
    pwsh -NoLogo -NoProfile -File js/build_lib.ps1

[linux]
js-lib:
    sh js/build_lib.sh

[macos]
js-lib:
    sh js/build_lib.sh

# Windows-only: build libonaz_qjs.lib here, then `just check` + the js tests.
[windows]
js-windows:
    pwsh -NoLogo -NoProfile -File js/build_lib.ps1
    odin check js -collection:onaz=. -no-entry-point {{ vet }}
    odin test js -collection:onaz=. {{ vet }} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

# Cross-check the js package for Windows and macOS (check only; no archive
# is built for those targets here). Run on any host with Odin.
check-js-cross:
    odin check js -collection:onaz=. -no-entry-point -target:windows_amd64 {{ vet }}
    odin check js -collection:onaz=. -no-entry-point -target:darwin_arm64 {{ vet }}
    odin check js -collection:onaz=. -no-entry-point -target:darwin_amd64 {{ vet }}
