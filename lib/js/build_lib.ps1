# Builds lib/libonaz_qjs.lib (next to this script) from pinned quickjs-ng 0.17.0
# C sources plus the local shim (c/shim.c). Windows counterpart of build_lib.sh.
#
# Toolchain: MSVC Build Tools (cl.exe + lib.exe) if present, else clang-cl.
# Odin needs MSVC on Windows anyway; cl is the expected path. Flags /O2 /MD
# match Odin's default CRT (dynamic MSVC runtime) so the archive links into
# Odin binaries without a CRT mismatch. Defines: QUICKJS_NG_BUILD (same as the
# POSIX build) and _CRT_SECURE_NO_WARNINGS for the POSIX-named CRT calls
# QuickJS uses. No _GNU_SOURCE on MSVC; quickjs.h selects the Windows path via
# _WIN32. C11 via /std:c11.
#
# Source directory, in order (same order as build_lib.sh):
#   1. $env:ONAZ_QUICKJS_NG_DIR (fallback $env:QUICKJS_NG_DIR) - an existing
#      quickjs-ng 0.17.0 checkout containing quickjs.c.
#   2. vendor\quickjs-ng-0.17.0 next to this script (js\vendor\ in a checkout);
#      that directory is git-ignored.
# If neither exists the script fails naming both options. It never downloads.
#
# Rebuild rule: the .lib is reused only when lib\.libonaz_qjs.source records
# the same canonical source directory and no source is newer than the .lib.
# Switching ONAZ_QUICKJS_NG_DIR therefore always rebuilds.
#
# Usage (PowerShell 7):
#   pwsh js/build_lib.ps1
#   $env:ONAZ_QUICKJS_NG_DIR = "C:\src\quickjs-ng-0.17.0"; pwsh js/build_lib.ps1
#   just js-windows   (from packages/onaz; see ../justfile)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = (Get-Location).Path }

$vendor = $env:ONAZ_QUICKJS_NG_DIR
if (-not $vendor) { $vendor = $env:QUICKJS_NG_DIR }
if (-not $vendor) { $vendor = Join-Path $scriptDir "vendor\quickjs-ng-0.17.0" }
if (-not (Test-Path -LiteralPath $vendor -PathType Container)) {
    Write-Error "build_lib.ps1: QuickJS source directory not found: $vendor. Set ONAZ_QUICKJS_NG_DIR to an existing pinned quickjs-ng 0.17.0 directory containing quickjs.c, or place one at $scriptDir\vendor\quickjs-ng-0.17.0 (this script downloads nothing)."
    exit 1
}
$vendor = (Resolve-Path -LiteralPath $vendor).Path

$outDir = Join-Path $scriptDir "lib"
$out = Join-Path $outDir "libonaz_qjs.lib"
$stamp = Join-Path $outDir ".libonaz_qjs.source"
$shim = Join-Path $scriptDir "c\shim.c"

function Require-File([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Write-Error "build_lib.ps1: missing source $Path. Set ONAZ_QUICKJS_NG_DIR to an existing pinned quickjs-ng 0.17.0 directory containing quickjs.c, or place one at $scriptDir\vendor\quickjs-ng-0.17.0 (this script downloads nothing)."
        exit 1
    }
}
Require-File (Join-Path $vendor "quickjs.c")
Require-File (Join-Path $vendor "dtoa.c")
Require-File (Join-Path $vendor "libregexp.c")
Require-File (Join-Path $vendor "libunicode.c")
Require-File (Join-Path $vendor "quickjs.h")
Require-File $shim

if ((Test-Path -LiteralPath $out -PathType Leaf) -and (Test-Path -LiteralPath $stamp -PathType Leaf)) {
    $stampVendor = (Get-Content -LiteralPath $stamp -Raw).Trim()
    if ($stampVendor -eq $vendor) {
        $outTime = (Get-Item -LiteralPath $out).LastWriteTimeUtc
        $sources = @(
            (Join-Path $vendor "quickjs.c"),
            (Join-Path $vendor "dtoa.c"),
            (Join-Path $vendor "libregexp.c"),
            (Join-Path $vendor "libunicode.c"),
            (Join-Path $vendor "quickjs.h"),
            $shim,
            $PSCommandPath
        )
        $stale = $false
        foreach ($src in $sources) {
            if ((Get-Item -LiteralPath $src).LastWriteTimeUtc -gt $outTime) { $stale = $true; break }
        }
        if (-not $stale) { exit 0 }
    }
}

# Pick the compiler: cl preferred, clang-cl fallback. lib.exe (or llvm-lib)
# archives. Fail with the exact fix when neither exists.
$cc = Get-Command cl -ErrorAction SilentlyContinue
$libTool = Get-Command lib -ErrorAction SilentlyContinue
if ($cc) {
    $ccExe = $cc.Source
    $archiver = if ($libTool) { $libTool.Source } else { $null }
    $common = @("/O2", "/MD", "/std:c11", "/DQUICKJS_NG_BUILD", "/D_CRT_SECURE_NO_WARNINGS", "/I$vendor")
} else {
    $clangCl = Get-Command clang-cl -ErrorAction SilentlyContinue
    $llvmLib = Get-Command llvm-lib -ErrorAction SilentlyContinue
    if (-not $clangCl) {
        Write-Error "build_lib.ps1: no C compiler found (looked for cl and clang-cl on PATH). Install Visual Studio Build Tools with 'Desktop development with C++' (https://visualstudio.microsoft.com/downloads/#build-tools-for-visual-studio-2022) or LLVM clang-cl, open a Developer PowerShell for VS 2022 so cl/lib are on PATH, then re-run: pwsh js/build_lib.ps1"
        exit 1
    }
    $ccExe = $clangCl.Source
    $archiver = if ($llvmLib) { $llvmLib.Source } else { $null }
    $common = @("/O2", "/MD", "/std:c11", "/DQUICKJS_NG_BUILD", "/D_CRT_SECURE_NO_WARNINGS", "/I$vendor")
}
if (-not $archiver) {
    Write-Error "build_lib.ps1: no archiver found (looked for lib and llvm-lib on PATH). Install Visual Studio Build Tools with 'Desktop development with C++' or LLVM, open a Developer PowerShell for VS 2022 so lib is on PATH, then re-run: pwsh js/build_lib.ps1"
    exit 1
}

New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("onaz-qjs-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
try {
    $objs = @()
    $units = @(
        @{ Src = (Join-Path $vendor "quickjs.c");   Obj = "quickjs.obj" },
        @{ Src = (Join-Path $vendor "dtoa.c");      Obj = "dtoa.obj" },
        @{ Src = (Join-Path $vendor "libregexp.c"); Obj = "libregexp.obj" },
        @{ Src = (Join-Path $vendor "libunicode.c");Obj = "libunicode.obj" },
        @{ Src = $shim;                             Obj = "shim.obj" }
    )
    foreach ($u in $units) {
        $objPath = Join-Path $tmpDir $u.Obj
        & $ccExe @common /c $u.Src /Fo$objPath
        if ($LASTEXITCODE -ne 0) { throw "build_lib.ps1: compile failed for $($u.Src) (exit $LASTEXITCODE)" }
        $objs += $objPath
    }
    $tmpOut = Join-Path $tmpDir "libonaz_qjs.lib"
    & $archiver /OUT:$tmpOut @objs
    if ($LASTEXITCODE -ne 0) { throw "build_lib.ps1: archive failed (exit $LASTEXITCODE)" }
    Move-Item -Force -LiteralPath $tmpOut -Destination $out
    $tmpStamp = Join-Path $tmpDir "libonaz_qjs.source"
    Set-Content -LiteralPath $tmpStamp -Value $vendor -Encoding ascii -NoNewline
    Add-Content -LiteralPath $tmpStamp -Value "" -Encoding ascii
    Move-Item -Force -LiteralPath $tmpStamp -Destination $stamp
}
finally {
    Remove-Item -Recurse -Force -LiteralPath $tmpDir -ErrorAction SilentlyContinue
}
