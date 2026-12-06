# Print each HTML in a plan file with headless Edge.
#
# Why not from Python: on this machine Edge launched through Python's subprocess
# hangs (no PDF, never exits), while PowerShell Start-Process finishes in ~1-2 s.
# So printing lives in this script and the Python builder is split into stages.
#
# Usage: powershell -NoProfile -File print_plan.ps1 -Plan build\plan1.json
#
# Keep this file ASCII-only: Windows PowerShell 5.1 reads BOM-less files as ANSI
# and would garble any non-ASCII text.

param(
    [Parameter(Mandatory = $true)][string]$Plan,
    [int]$TimeoutSeconds = 120
)

$ErrorActionPreference = "Stop"

$edgeCandidates = @(
    "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
)
$edge = $edgeCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $edge) { Write-Error "msedge.exe not found"; exit 2 }
if (-not (Test-Path $Plan)) { Write-Error "plan file not found: $Plan"; exit 2 }

$planDir = Split-Path -Parent (Resolve-Path $Plan)
$profile = Join-Path $planDir "ep-print"
Remove-Item $profile -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $profile | Out-Null

# Kill headless Edge left over from earlier attempts so the profile dir is free.
Get-Process msedge -ErrorAction SilentlyContinue |
    Where-Object { $_.MainWindowTitle -eq "" } |
    ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }

$jobs = Get-Content $Plan -Raw | ConvertFrom-Json
$failed = 0
foreach ($job in $jobs) {
    if (Test-Path $job.pdf) { Remove-Item $job.pdf -Force -ErrorAction SilentlyContinue }
    $url = ([System.Uri]$job.html).AbsoluteUri
    $proc = Start-Process -FilePath $edge `
        -ArgumentList "--headless=new", "--disable-gpu", "--no-pdf-header-footer", "--no-first-run",
                      "--disable-background-mode", "--user-data-dir=$profile",
                      "--print-to-pdf=$($job.pdf)", $url `
        -PassThru -WindowStyle Hidden

    if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
        $proc.Kill()
        Write-Host ("  TIMEOUT  " + (Split-Path $job.html -Leaf))
        $failed++
        continue
    }
    if (-not (Test-Path $job.pdf)) {
        Write-Host ("  MISSING  " + (Split-Path $job.html -Leaf))
        $failed++
        continue
    }
    $kb = [math]::Round((Get-Item $job.pdf).Length / 1KB, 0)
    Write-Host ("  OK  {0,-24} {1,6} KB" -f (Split-Path $job.pdf -Leaf), $kb)
}

if ($failed -gt 0) { Write-Host "failed: $failed" }
exit $failed