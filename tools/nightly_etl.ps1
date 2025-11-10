param(
  [int]$Hour = 1,
  [int]$Minute = 30,
  [switch]$RunNow
)

$ErrorActionPreference = 'Stop'
$ETL_DIR = "C:\Users\abhia\OneDrive\Documents\etl-mongo-pg"
$ETL_CMD = "node `"$ETL_DIR\src\orchestrator.js`""

function Get-NextRunTime([int]$h, [int]$m) {
  $now = Get-Date
  $todayRun = (Get-Date -Hour $h -Minute $m -Second 0)
  if ($todayRun -le $now) { return $todayRun.AddDays(1) } else { return $todayRun }
}

function Invoke-ETL {
  $stamp = (Get-Date -Format "yyyy-MM-dd")
  $log = Join-Path $ETL_DIR "logs\etl_$stamp.log"
  Push-Location $ETL_DIR
  Write-Host "Starting ETL at $(Get-Date -Format o) ..."
  "`n===== $(Get-Date -Format o) : starting ETL =====" | Out-File -FilePath $log -Append -Encoding utf8
  cmd /c $ETL_CMD 1>> $log 2>&1
  $code = $LASTEXITCODE
  "Exit code: $code" | Out-File -FilePath $log -Append -Encoding utf8
  "===== $(Get-Date -Format o) : finished ETL =====`n" | Out-File -FilePath $log -Append -Encoding utf8
  Pop-Location
  Write-Host "ETL finished with exit code $code"
  return $code
}

if ($RunNow) {
  $ec = Invoke-ETL
  exit $ec
}

while ($true) {
  try {
    $next = Get-NextRunTime -h $Hour -m $Minute
    $wait = [int]([Math]::Ceiling(($next - (Get-Date)).TotalSeconds))
    Write-Host "Nightly ETL sleeping until $next (in $wait sec)..."

    while ($wait -gt 0) {
      $chunk = [Math]::Min(300, $wait)
      Start-Sleep -Seconds $chunk
      $wait -= $chunk
    }

    $code = Invoke-ETL
    if ($code -ne 0) {
      $errlog = Join-Path $ETL_DIR "logs\etl_errors.log"
      "$(Get-Date -Format o) :: ETL failed with code $code" | Out-File -FilePath $errlog -Append -Encoding utf8
    }
  }
  catch {
    $errlog = Join-Path $ETL_DIR "logs\etl_errors.log"
    "$(Get-Date -Format o) :: $_" | Out-File -FilePath $errlog -Append -Encoding utf8
    Write-Host "Error: $_"
  }

  Start-Sleep -Seconds 60
}
