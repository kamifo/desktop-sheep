# Builds a release DesktopSheep.exe and copies it, with the Swift runtime DLLs it needs, into
# a folder that runs on any Windows 10/11 machine without the Swift toolchain.
# Usage: scripts\package-windows.ps1 [-OutDir dist\DesktopSheep-windows] [-Zip dist\DesktopSheep-windows.zip]
param(
    [string]$OutDir = 'dist\DesktopSheep-windows',
    [string]$Zip = ''
)
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

swift build -c release
if ($LASTEXITCODE -ne 0) { throw 'swift build failed' }
$binDir = (swift build -c release --show-bin-path).Trim()
$exe = Join-Path $binDir 'DesktopSheep.exe'

# The Swift runtime lives next to swiftCore.dll on the PATH (the toolchain's Runtimes folder).
$runtimeDir = Split-Path (Get-Command swiftCore.dll -CommandType Application).Source
$readobj = (Get-Command llvm-readobj).Source

if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
New-Item -ItemType Directory -Force $OutDir | Out-Null
Copy-Item $exe $OutDir

# Walk the import tables and copy every DLL that comes from the Swift runtime folder.
$queue = [System.Collections.Generic.Queue[string]]::new()
$queue.Enqueue($exe)
$seen = @{}
while ($queue.Count -gt 0) {
    $file = $queue.Dequeue()
    $imports = & $readobj --coff-imports $file | Select-String -Pattern '^\s*Name:\s*(\S+\.dll)\s*$' |
        ForEach-Object { $_.Matches[0].Groups[1].Value }
    foreach ($dll in $imports) {
        $key = $dll.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $candidate = Join-Path $runtimeDir $dll
        if (Test-Path $candidate) {
            Copy-Item $candidate $OutDir
            $queue.Enqueue($candidate)
        }
    }
}

Copy-Item LICENSE $OutDir
Get-ChildItem $OutDir | Format-Table Name, Length
if ($Zip) {
    if (Test-Path $Zip) { Remove-Item $Zip }
    Compress-Archive -Path (Join-Path $OutDir '*') -DestinationPath $Zip
    Write-Host "Built $Zip"
} else {
    Write-Host "Built $OutDir"
}
