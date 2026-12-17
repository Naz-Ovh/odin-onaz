// Generates configurable PowerShell 7 online installer (`install.ps1`)
// that reads `windows-manifest.json`, downloads the matching `.msi`,
// verifies SHA-256, and invokes `msiexec.exe` (user, machine, quiet,
// passive, custom dir, or uninstall). Zero hardcoded app URLs.
package pack_windows

import "core:fmt"
import "core:strings"
import pack "onaz:pack/core"

Pwsh_Script_Options :: struct {
	app_name:             string,
	pkg_id:               string,
	upgrade_code:         string,
	default_base_url:     string,
	version_url_template: string,
	manifest_file:        string,
	script_file_name:     string,
}

// render_pwsh_script builds a configurable PowerShell 7 installer script.
@(require_results)
render_pwsh_script :: proc(opts: Pwsh_Script_Options, allocator := context.allocator) -> (string, pack.Error) {
	if len(opts.app_name) == 0 || len(opts.default_base_url) == 0 {
		return "", .Bad_Input
	}
	manifest := opts.manifest_file if len(opts.manifest_file) > 0 else "windows-manifest.json"
	ver_tpl := opts.version_url_template if len(opts.version_url_template) > 0 else strings.trim_right(opts.default_base_url, "/")
	pkg_id := opts.pkg_id if len(opts.pkg_id) > 0 else opts.app_name

	out := PWSH_TEMPLATE
	out, _ = strings.replace_all(out, "@APP_NAME@", opts.app_name, context.temp_allocator)
	out, _ = strings.replace_all(out, "@PKG_ID@", pkg_id, context.temp_allocator)
	out, _ = strings.replace_all(out, "@UPGRADE_CODE@", opts.upgrade_code, context.temp_allocator)
	out, _ = strings.replace_all(out, "@DEFAULT_BASE_URL@", strings.trim_right(opts.default_base_url, "/"), context.temp_allocator)
	out, _ = strings.replace_all(out, "@VERSION_URL_TEMPLATE@", strings.trim_right(ver_tpl, "/"), context.temp_allocator)
	out, _ = strings.replace_all(out, "@MANIFEST_FILE@", manifest, context.temp_allocator)

	cloned, cerr := strings.clone(out, allocator)
	if cerr != nil {
		return "", .Alloc_Failed
	}
	return cloned, .None
}

// write_pwsh_script renders and atomically writes <out_dir>/<script_file_name>.
@(require_results)
write_pwsh_script :: proc(opts: Pwsh_Script_Options, out_dir: string, file_name := "install.ps1", allocator := context.allocator) -> (string, pack.Error) {
	fname := opts.script_file_name if len(opts.script_file_name) > 0 else file_name
	if len(out_dir) == 0 || len(fname) == 0 {
		return "", .Bad_Input
	}
	txt, rerr := render_pwsh_script(opts, context.temp_allocator)
	if rerr != .None {
		return "", rerr
	}
	path := fmt.aprintf("%s/%s", strings.trim_right(out_dir, "/\\"), fname, allocator = allocator)
	if len(path) == 0 {
		return "", .Alloc_Failed
	}
	if werr := pack.write_file_atomic(path, transmute([]u8)txt, false); werr != .None {
		delete(path, allocator)
		return "", werr
	}
	return path, .None
}

@(private = "file")
PWSH_TEMPLATE :: `#Requires -Version 7.0
# @APP_NAME@ Windows PowerShell 7 online installer.
[CmdletBinding()]
param(
    [string]$Version = "",
    [string]$BaseUrl = "",
    [ValidateSet("user", "machine")]
    [string]$Scope = "user",
    [string]$Dir = "",
    [switch]$Quiet,
    [switch]$Passive,
    [switch]$Uninstall,
    [switch]$NoVerify
)

$ErrorActionPreference = "Stop"

$AppName = "@APP_NAME@"
$PkgId = "@PKG_ID@"
$UpgradeCode = "@UPGRADE_CODE@"
$DefaultBaseUrl = "@DEFAULT_BASE_URL@"
$VersionUrlTemplate = "@VERSION_URL_TEMPLATE@"
$ManifestFile = "@MANIFEST_FILE@"

function Find-InstalledProductCode {
    $roots = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    foreach ($root in $roots) {
        if (-not (Test-Path (Split-Path $root -Parent))) { continue }
        $items = Get-ItemProperty $root -ErrorAction SilentlyContinue
        foreach ($item in $items) {
            if ($item.DisplayName -eq $AppName -and $item.PSChildName -match '^\{[0-9A-Fa-f-]+\}$') {
                return $item.PSChildName
            }
        }
    }
    return $null
}

if ($Uninstall) {
    $code = Find-InstalledProductCode
    if (-not $code) {
        Write-Host "$AppName is not installed."
        exit 0
    }
    $args = @("/x", $code)
    if ($Quiet) { $args += "/qn" }
    elseif ($Passive) { $args += "/passive" }
    Write-Host "Removing $AppName ($code)..."
    $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList $args -Wait -PassThru
    exit $proc.ExitCode
}

if (-not $BaseUrl) {
    if ($Version) {
        $BaseUrl = $VersionUrlTemplate.Replace("@VERSION@", $Version.TrimStart("v"))
    } else {
        $BaseUrl = $DefaultBaseUrl
    }
}
$BaseUrl = $BaseUrl.TrimEnd("/")

$manifestUrl = "$BaseUrl/$ManifestFile"
Write-Host "Fetching $manifestUrl..."
$manifest = Invoke-RestMethod -Uri $manifestUrl -UseBasicParsing
$msiMeta = $manifest.artifacts.msi
if (-not $msiMeta -or -not $msiMeta.file) {
    throw "Manifest missing artifacts.msi.file"
}

$msiName = [string]$msiMeta.file
$msiUrl = "$BaseUrl/$msiName"
$tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "$PkgId-setup-$PID"
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
try {
    $msiPath = Join-Path $tmpDir $msiName
    Write-Host "Downloading $msiUrl..."
    Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath -UseBasicParsing

    if (-not $NoVerify -and $msiMeta.sha256) {
        $actual = (Get-FileHash -Path $msiPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $expected = ([string]$msiMeta.sha256).ToLowerInvariant()
        if ($actual -ne $expected) {
            throw "SHA-256 mismatch for ${msiName}: expected $expected, got $actual"
        }
    }

    $msiArgs = @("/i", ('"{0}"' -f $msiPath))
    if ($Scope -eq "machine") {
        $msiArgs += @("ALLUSERS=1", "FDMSCOPE=machine")
    } else {
        $msiArgs += @("ALLUSERS=2", "MSIINSTALLPERUSER=1", "FDMSCOPE=user")
    }
    if ($Dir) {
        $msiArgs += ('FDMDIR="{0}"' -f $Dir)
    }
    if ($Quiet) { $msiArgs += "/qn" }
    elseif ($Passive) { $msiArgs += "/passive" }

    Write-Host "Running installer ($Scope)..."
    $proc = Start-Process -FilePath "msiexec.exe" -ArgumentList $msiArgs -Wait -PassThru
    exit $proc.ExitCode
} finally {
    Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
}
`
