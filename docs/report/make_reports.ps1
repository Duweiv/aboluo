# Build all three report PDFs end to end.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File make_reports.ps1
#
# Steps: plan1 (HTML) -> print pass 1 -> plan2 (TOC page numbers) -> print pass 2
#        -> finish (stamp page numbers, merge cover, self-check)
#
# Keep this file ASCII-only: Windows PowerShell 5.1 reads BOM-less files as ANSI.

param(
    [string]$Only = ""
)

$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Resolve-Path (Join-Path $here "..\..")
$py = Join-Path $root "backend\.venv\Scripts\python.exe"
if (-not (Test-Path $py)) { Write-Error "venv python not found: $py"; exit 2 }

$env:PYTHONIOENCODING = "utf-8"
Push-Location $here
try {
    $onlyArg = @()
    if ($Only -ne "") { $onlyArg = @("--only", $Only) }

    Write-Host "=== 1/5 HTML (plan1) ==="
    & $py -X utf8 build.py --stage plan1 @onlyArg
    if ($LASTEXITCODE -ne 0) { throw "plan1 failed" }

    Write-Host "=== 2/5 print pass 1 ==="
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here "print_plan.ps1") -Plan (Join-Path $here "build\plan1.json")
    if ($LASTEXITCODE -ne 0) { throw "print pass 1 failed" }

    Write-Host "=== 3/5 TOC page numbers (plan2) ==="
    & $py -X utf8 build.py --stage plan2
    if ($LASTEXITCODE -ne 0) { throw "plan2 failed" }

    Write-Host "=== 4/5 print pass 2 ==="
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here "print_plan.ps1") -Plan (Join-Path $here "build\plan2.json")
    if ($LASTEXITCODE -ne 0) { throw "print pass 2 failed" }

    Write-Host "=== 5/5 stamp + merge + verify ==="
    & $py -X utf8 build.py --stage finish
    if ($LASTEXITCODE -ne 0) { Write-Host "self-check reported problems"; exit $LASTEXITCODE }

    Write-Host ""
    Get-ChildItem (Join-Path $here "dist") -Filter *.pdf |
        ForEach-Object { Write-Host ("  {0}  {1:N1} MB" -f $_.Name, ($_.Length / 1MB)) }
}
finally {
    Pop-Location
}