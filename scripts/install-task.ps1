# mem-relief install-task.ps1 v5 - ONE-TIME setup (run elevated via the desktop .cmd).
# Creates task 'OpenCodeMemRelief' that runs AS YOU with HIGHEST privileges.
#
# WHY THIS IS BETTER THAN A SYSTEM TASK (v1-v4 pain):
#  - Flushing standby/modified lists needs SeProfileSingleProcess, which an Administrator
#    account has by default. A task with /RL HIGHEST runs with your FULL admin token and
#    never shows UAC again.
#  - You OWN the task, so query/run rights need no SDDL/NTFS grants at all - which was the
#    whole v1-v4 struggle (SecurityDescriptor setter missing, RegisterTaskDefinition binder
#    bug SO-2000674, no Set-ScheduledTask -Sddl on this box, DACL read-back unreliable).
# SYSTEM task kept only as fallback for non-admin accounts.
# Remove all: schtasks /Delete /TN OpenCodeMemRelief /F
# ASCII-only (cp866 consoles).
$ErrorActionPreference = 'Stop'
$base = 'C:\Tools\mem-relief'
$results = Join-Path $base 'results'
$script = Join-Path $base 'relief.ps1'
$request = Join-Path $results 'request.json'

if (-not (Test-Path -LiteralPath $script)) { throw "missing $script" }
if (-not (Test-Path -LiteralPath $results)) { New-Item -ItemType Directory -Path $results | Out-Null }

# keep a copy of this installer next to the script for future repairs
$self = $MyInvocation.MyCommand.Path
if ($self -and ((Split-Path -Parent $self) -ne $base)) {
  Copy-Item -LiteralPath $self -Destination (Join-Path $base 'install-task.ps1') -Force -ErrorAction SilentlyContinue
}

# --- 1. ACLs: SYSTEM+Admins full on the folder, Users read+exec; results writable -----------
icacls $base /inheritance:r /grant "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-32-545:RX" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls base failed ($LASTEXITCODE)" }
icacls $results /inheritance:r /grant "*S-1-5-18:(OI)(CI)F" "*S-1-5-32-544:(OI)(CI)F" "*S-1-5-32-545:(OI)(CI)F" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls results failed ($LASTEXITCODE)" }
Write-Output "ACL locked: $base (Users: RX), $results (Users: full)"

# --- 2. the task ------------------------------------------------------------------------------
schtasks /Delete /TN "OpenCodeMemRelief" /F 2>$null | Out-Null
$user = "$env:USERDOMAIN\$env:USERNAME"
$action = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`" -RequestFile `"$request`""
$mode = 'user'
schtasks /Create /TN "OpenCodeMemRelief" /TR $action /SC ONCE /ST 23:59 /RU $user /RL HIGHEST /F | Out-Null
if ($LASTEXITCODE -ne 0) {
  Write-Output "NOTE: user/HIGHEST task rejected ($LASTEXITCODE) - account not in Administrators? falling back to SYSTEM task"
  $mode = 'system'
  schtasks /Create /TN "OpenCodeMemRelief" /TR $action /SC ONCE /ST 23:59 /RU SYSTEM /F | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "schtasks /Create failed ($LASTEXITCODE)" }
  $m = [regex]::Match((whoami /user /fo csv | Out-String), 'S-1-5-21-\d+-\d+-\d+-\d+')
  if (-not $m.Success) { throw "cannot resolve user SID" }
  icacls (Join-Path $env:SystemRoot 'System32\Tasks\OpenCodeMemRelief') /grant "*$($m.Value):RX" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "cannot grant run permission ($LASTEXITCODE)" }
  Write-Output "SYSTEM task created + NTFS RX granted to $($m.Value) (cache ops may be skipped at runtime)."
} else {
  Write-Output "Task 'OpenCodeMemRelief' registered as $user, HIGHEST privileges, no password, no UAC."
}

# --- 3. verify the definition is what we think ------------------------------------------------
$xml = [xml](schtasks /Query /TN OpenCodeMemRelief /XML)
$principal = $xml.Task.Principal
$runLevel = $principal.RunLevel
$userId = $principal.UserId
Write-Output "verify: principal UserId=$userId RunLevel=$runLevel"
if ($mode -eq 'user') {
  if ($runLevel -ne 'HighestAvailable') { throw "RunLevel is $runLevel, expected HighestAvailable" }
  if ($userId -notmatch [regex]::Escape($env:USERNAME)) { throw "UserId is $userId, expected $env:USERNAME" }
}
Write-Output ""
Write-Output "DONE AND VERIFIED. OpenCode needs no restart: the pill and free_memory will"
Write-Output "detect the task and run privileged cleaning WITHOUT UAC from now on."
Write-Output "Uninstall: schtasks /Delete /TN OpenCodeMemRelief /F"
