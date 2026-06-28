<#
.SYNOPSIS
    Compiles src/FpsTweaker.ps1 into a standalone, self-elevating FpsTweaker.exe.

.DESCRIPTION
    Installs the ps2exe module (if missing) and packages the GUI script into a single
    .exe that requests Administrator rights on launch. Run this on Windows PowerShell
    5.1 or PowerShell 7+.

.EXAMPLE
    pwsh -ExecutionPolicy Bypass -File build/Build-Exe.ps1
#>
[CmdletBinding()]
param(
    [string]$Source  = (Join-Path $PSScriptRoot '..\src\FpsTweaker.ps1'),
    [string]$OutDir  = (Join-Path $PSScriptRoot '..\dist'),
    [string]$Version = '1.0.0',
    [string]$IconPath = (Join-Path $PSScriptRoot '..\assets\icon.ico')
)

$ErrorActionPreference = 'Stop'
$Source = (Resolve-Path $Source).Path
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$out = Join-Path $OutDir 'FpsTweaker.exe'

Write-Host "Ensuring ps2exe is available..." -ForegroundColor Cyan
if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    try { Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue } catch {}
    Install-Module -Name ps2exe -Scope CurrentUser -Force -AllowClobber
}
Import-Module ps2exe -Force

$psexeArgs = @{
    inputFile    = $Source
    outputFile   = $out
    noConsole    = $true
    requireAdmin = $true
    title        = 'FPS Tweaker'
    description  = 'Windows & Fortnite low-latency / high-FPS tweak utility'
    company      = 'FPS Tweaker'
    product      = 'FPS Tweaker'
    version      = $Version
    copyright    = "(c) $(Get-Date -Format yyyy)"
}
if (Test-Path $IconPath) { $psexeArgs.iconFile = $IconPath }

Write-Host "Building $out ..." -ForegroundColor Cyan
Invoke-ps2exe @psexeArgs

if (Test-Path $out) {
    $size = [math]::Round((Get-Item $out).Length / 1KB, 1)
    Write-Host "Built FpsTweaker.exe ($size KB) -> $out" -ForegroundColor Green
} else {
    throw "Build failed: $out was not produced."
}
