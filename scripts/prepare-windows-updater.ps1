[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$version = '0.9.4'
$checksum = '6037df37fc263bd1650a1c4949681a9d40ffe991d01f35892a406cb5d103c976'
$cache = Join-Path $root '.build/windows/packages'
New-Item -ItemType Directory -Path $cache -Force | Out-Null
$archive = Join-Path $cache "WinSparkle-$version.zip"
if (-not (Test-Path -LiteralPath $archive)) {
    Invoke-WebRequest "https://github.com/vslavik/winsparkle/releases/download/v$version/WinSparkle-$version.zip" -OutFile $archive
}
if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant() -cne $checksum) {
    throw 'WinSparkle archive SHA-256 does not match the pinned official release.'
}
# Re-expand only the checksum-verified archive; never trust a previously extracted DLL.
Expand-Archive -LiteralPath $archive -DestinationPath $cache -Force
$directory = Join-Path $cache "WinSparkle-$version"
foreach ($file in @('x64/Release/WinSparkle.dll', 'COPYING', 'COPYING.expat')) {
    if (-not (Test-Path -LiteralPath (Join-Path $directory $file) -PathType Leaf)) {
        throw "WinSparkle release is missing $file."
    }
}
Write-Output $directory
