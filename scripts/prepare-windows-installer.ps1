[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$version = '6.7.3'
$checksum = '9c73c3bae7ed48d44112a0f48e66742c00090bdb5bef71d9d3c056c66e97b732'
$cache = Join-Path $root '.build/windows/packages'
New-Item -ItemType Directory -Path $cache -Force | Out-Null
$setup = Join-Path $cache "innosetup-$version.exe"
if (-not (Test-Path -LiteralPath $setup)) {
    Invoke-WebRequest "https://github.com/jrsoftware/issrc/releases/download/is-6_7_3/innosetup-$version.exe" -OutFile $setup
}
if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant() -cne $checksum) {
    throw 'Inno Setup SHA-256 does not match the pinned official release.'
}
$destination = Join-Path $cache "innosetup-$version"
$start = [Diagnostics.ProcessStartInfo]::new($setup)
$start.UseShellExecute = $false
foreach ($argument in @('/VERYSILENT', '/SP-', '/NORESTART', '/SUPPRESSMSGBOXES', '/CURRENTUSER', '/NOICONS', "/DIR=$destination")) {
    $start.ArgumentList.Add($argument)
}
$process = [Diagnostics.Process]::Start($start)
$process.WaitForExit()
if ($process.ExitCode -ne 0) { throw "Inno Setup installation failed ($($process.ExitCode))." }
$compiler = Join-Path $destination 'ISCC.exe'
if (-not (Test-Path -LiteralPath $compiler)) { throw 'Inno Setup compiler is missing.' }
Write-Output $compiler
