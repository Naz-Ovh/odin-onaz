# Builds lib/libonaz_secp256k1.lib (next to this script) from pinned
# libsecp256k1 v0.8.0 C sources plus the local shim (c/shim.c). Windows
# counterpart of build_lib.sh. See README.md.
#
# Toolchain: MSVC Build Tools (cl.exe + lib.exe) if present, else clang-cl.
# Odin needs MSVC on Windows anyway; cl is the expected path. Flags /O2 /MD
# match Odin's default CRT (dynamic MSVC runtime) so the archive links into
# Odin binaries without a CRT mismatch. Defines mirror build_lib.sh:
# ENABLE_MODULE_RECOVERY=1, ENABLE_MODULE_ECDH=1, ECMULT_WINDOW_SIZE=15,
# COMB_BLOCKS=43, COMB_TEETH=6 (the CMake default 86 KiB signing table; the
# shipped precomputed_ecmult_gen.c carries tables for (2,5), (11,6) and
# (43,6) only), plus SECP256K1_NO_API_VISIBILITY_ATTRIBUTES and
# _CRT_SECURE_NO_WARNINGS. No _GNU_SOURCE on MSVC. C11 via /std:c11.
#
# Source directory, in order (same order as build_lib.sh):
#   1. $env:ONAZ_SECP256K1_DIR (fallback $env:SECP256K1_DIR) - an existing
#      libsecp256k1 v0.8.0 checkout containing src\secp256k1.c.
#   2. vendor\secp256k1-0.8.0 next to this script (crypto\secp256k1\vendor\
#      in a checkout); that directory is git-ignored.
# If neither exists the script fails naming both options. It never downloads.
#
# Rebuild rule: the .lib is reused only when lib\.libonaz_secp256k1.source
# records the same canonical source directory and no source is newer than
# the .lib. Switching ONAZ_SECP256K1_DIR therefore always rebuilds.
#
# Usage (PowerShell 7):
#   pwsh crypto/secp256k1/build_lib.ps1
#   $env:ONAZ_SECP256K1_DIR = "C:\src\secp256k1-0.8.0"; pwsh crypto/secp256k1/build_lib.ps1
#
# Wasm32 (js_wasm32): this script does not build
# lib/libonaz_secp256k1.wasm.o. Use `sh crypto/secp256k1/build_lib.sh wasm`
# from a POSIX shell (WSL/Git Bash or another host) with clang's wasm32
# target, wasm-ld and Odin's vendor/libc-shim headers; see README.md.

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = (Get-Location).Path }

$vendor = $env:ONAZ_SECP256K1_DIR
if (-not $vendor) { $vendor = $env:SECP256K1_DIR }
if (-not $vendor) { $vendor = Join-Path $scriptDir "vendor\secp256k1-0.8.0" }
if (-not (Test-Path -LiteralPath $vendor -PathType Container)) {
    Write-Error "build_lib.ps1: libsecp256k1 source directory not found: $vendor. Set ONAZ_SECP256K1_DIR to an existing pinned libsecp256k1 v0.8.0 directory containing src\secp256k1.c, or place one at $scriptDir\vendor\secp256k1-0.8.0 (this script downloads nothing)."
    exit 1
}
$vendor = (Resolve-Path -LiteralPath $vendor).Path

$outDir = Join-Path $scriptDir "lib"
$out = Join-Path $outDir "libonaz_secp256k1.lib"
$stamp = Join-Path $outDir ".libonaz_secp256k1.source"
$shim = Join-Path $scriptDir "c\shim.c"

function Require-File([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Write-Error "build_lib.ps1: missing source $Path. Set ONAZ_SECP256K1_DIR to an existing pinned libsecp256k1 v0.8.0 directory containing src\secp256k1.c, or place one at $scriptDir\vendor\secp256k1-0.8.0 (this script downloads nothing)."
        exit 1
    }
}
Require-File (Join-Path $vendor "src\secp256k1.c")
Require-File (Join-Path $vendor "src\precomputed_ecmult.c")
Require-File (Join-Path $vendor "src\precomputed_ecmult_gen.c")
Require-File (Join-Path $vendor "include\secp256k1.h")
Require-File (Join-Path $vendor "include\secp256k1_recovery.h")
Require-File (Join-Path $vendor "include\secp256k1_ecdh.h")
Require-File $shim

if ((Test-Path -LiteralPath $out -PathType Leaf) -and (Test-Path -LiteralPath $stamp -PathType Leaf)) {
    $stampVendor = (Get-Content -LiteralPath $stamp -Raw).Trim()
    if ($stampVendor -eq $vendor) {
        $outTime = (Get-Item -LiteralPath $out).LastWriteTimeUtc
        $sources = @(
            (Join-Path $vendor "src\secp256k1.c"),
            (Join-Path $vendor "src\precomputed_ecmult.c"),
            (Join-Path $vendor "src\precomputed_ecmult_gen.c"),
            (Join-Path $vendor "include\secp256k1.h"),
            (Join-Path $vendor "include\secp256k1_recovery.h"),
            (Join-Path $vendor "include\secp256k1_ecdh.h"),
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
    $common = @("/O2", "/MD", "/std:c11", "/DENABLE_MODULE_RECOVERY=1", "/DENABLE_MODULE_ECDH=1", "/DECMULT_WINDOW_SIZE=15", "/DCOMB_BLOCKS=43", "/DCOMB_TEETH=6", "/DSECP256K1_NO_API_VISIBILITY_ATTRIBUTES", "/D_CRT_SECURE_NO_WARNINGS", "/I$(Join-Path $vendor 'include')", "/I$(Join-Path $vendor 'src')")
} else {
    $clangCl = Get-Command clang-cl -ErrorAction SilentlyContinue
    $llvmLib = Get-Command llvm-lib -ErrorAction SilentlyContinue
    if (-not $clangCl) {
        Write-Error "build_lib.ps1: no C compiler found (looked for cl and clang-cl on PATH). Install Visual Studio Build Tools with 'Desktop development with C++' (https://visualstudio.microsoft.com/downloads/#build-tools-for-visual-studio-2022) or LLVM clang-cl, open a Developer PowerShell for VS 2022 so cl/lib are on PATH, then re-run: pwsh crypto/secp256k1/build_lib.ps1"
        exit 1
    }
    $ccExe = $clangCl.Source
    $archiver = if ($llvmLib) { $llvmLib.Source } else { $null }
    $common = @("/O2", "/MD", "/std:c11", "/DENABLE_MODULE_RECOVERY=1", "/DENABLE_MODULE_ECDH=1", "/DECMULT_WINDOW_SIZE=15", "/DCOMB_BLOCKS=43", "/DCOMB_TEETH=6", "/DSECP256K1_NO_API_VISIBILITY_ATTRIBUTES", "/D_CRT_SECURE_NO_WARNINGS", "/I$(Join-Path $vendor 'include')", "/I$(Join-Path $vendor 'src')")
}
if (-not $archiver) {
    Write-Error "build_lib.ps1: no archiver found (looked for lib and llvm-lib on PATH). Install Visual Studio Build Tools with 'Desktop development with C++' or LLVM, open a Developer PowerShell for VS 2022 so lib is on PATH, then re-run: pwsh crypto/secp256k1/build_lib.ps1"
    exit 1
}

New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("onaz-secp256k1-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
try {
    $objs = @()
    $units = @(
        @{ Src = (Join-Path $vendor "src\secp256k1.c");           Obj = "secp256k1.obj" },
        @{ Src = (Join-Path $vendor "src\precomputed_ecmult.c");  Obj = "precomputed_ecmult.obj" },
        @{ Src = (Join-Path $vendor "src\precomputed_ecmult_gen.c"); Obj = "precomputed_ecmult_gen.obj" },
        @{ Src = $shim;                                            Obj = "shim.obj" }
    )
    foreach ($u in $units) {
        $objPath = Join-Path $tmpDir $u.Obj
        & $ccExe @common /c $u.Src /Fo$objPath
        if ($LASTEXITCODE -ne 0) { throw "build_lib.ps1: compile failed for $($u.Src) (exit $LASTEXITCODE)" }
        $objs += $objPath
    }
    $tmpOut = Join-Path $tmpDir "libonaz_secp256k1.lib"
    & $archiver /OUT:$tmpOut @objs
    if ($LASTEXITCODE -ne 0) { throw "build_lib.ps1: archive failed (exit $LASTEXITCODE)" }
    Move-Item -Force -LiteralPath $tmpOut -Destination $out
    $tmpStamp = Join-Path $tmpDir "libonaz_secp256k1.source"
    Set-Content -LiteralPath $tmpStamp -Value $vendor -Encoding ascii -NoNewline
    Add-Content -LiteralPath $tmpStamp -Value "" -Encoding ascii
    Move-Item -Force -LiteralPath $tmpStamp -Destination $stamp
}
finally {
    Remove-Item -Recurse -Force -LiteralPath $tmpDir -ErrorAction SilentlyContinue
}
