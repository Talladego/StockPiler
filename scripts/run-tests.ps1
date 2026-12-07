# Run every tests/*.lua suite with Lua 5.1. Does not pack or publish.
# Usage: pwsh ./scripts/run-tests.ps1
param()

$ErrorActionPreference = "Stop"
$root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$lua = if ($env:LUA) { $env:LUA } else { "lua5.1" }
$fail = 0
$files = Get-ChildItem -Path (Join-Path $root "tests") -Filter "*.lua" -File
foreach ($file in $files) {
    & $lua $file.FullName
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("FAIL {0}" -f $file.Name)
        $fail++
    }
}
if ($fail -ne 0) {
    Write-Host ("{0} suite(s) failed" -f $fail)
    exit 1
}
Write-Host ("{0} suite(s) passed" -f $files.Count)
