# mem-relief relief.ps1 v2 — frees RAM like Mem Reduct / ISLC / WinMemClean (native NT calls only):
#   cache ops : system working sets, modified list, standby lists (low-prio + full),
#               system file cache trim, registry hive reconciliation, page combining
#   deep mode : + per-process working-set trim with protect list
#   report    : + standby/modified/zero/file-cache counters before-after (ISLC-style gauge)
# Usage: relief.ps1 -RequestFile <json {jobId, mode:safe|deep, exclude[], dry_run}>
# Writes JSON report to results\<jobId>.json and stdout. All text ASCII on purpose (PS 5.1 encoding safety).
param([string]$RequestFile = '', [switch]$StdoutOnly, [switch]$Status)

$ErrorActionPreference = 'Stop'
$base = 'C:\Tools\mem-relief'
$resultsDir = Join-Path $base 'results'
if (-not (Test-Path -LiteralPath $resultsDir)) { New-Item -ItemType Directory -Path $resultsDir -Force | Out-Null }

function Write-Report([string]$path, $obj) {
  $json = $obj | ConvertTo-Json -Depth 6
  if (-not $StdoutOnly) { [IO.File]::WriteAllText($path, $json, (New-Object Text.UTF8Encoding($false))) }
  Write-Output $json
}

if (-not $Status) {
  if (-not $RequestFile) {
    Write-Output (@{ ts = (Get-Date -Format 'o'); error = 'request file required (or use -Status)' } | ConvertTo-Json)
    exit 1
  }
  # --- request ---------------------------------------------------------------
  try {
    if (-not (Test-Path -LiteralPath $RequestFile)) {
      Write-Report (Join-Path $resultsDir ('stray-' + (Get-Date -Format 'yyyyMMddHHmmss') + '.json')) `
        @{ ts = (Get-Date -Format 'o'); error = 'request file not found (already consumed)' }
      exit 0
    }
    $req = (Get-Content -LiteralPath $RequestFile -Raw) | ConvertFrom-Json
    Remove-Item -LiteralPath $RequestFile -ErrorAction SilentlyContinue # one-shot request
  } catch {
    Write-Output (@{ ts = (Get-Date -Format 'o'); error = "bad request: $_" } | ConvertTo-Json)
    exit 1
  }
} else {
  $req = @{ jobId = ''; mode = 'safe'; dry_run = $true }
}

$jobId = [string]$req.jobId
if ($jobId -notmatch '^[A-Za-z0-9_\-]{1,64}$') { $jobId = 'job-' + (Get-Date -Format 'yyyyMMddHHmmss') }
$outFile = Join-Path $resultsDir ($jobId + '.json')
$mode = if ($req.mode -eq 'deep') { 'deep' } else { 'safe' }
$dry = [bool]$req.dry_run
$userExclude = @()
foreach ($e in @($req.exclude)) {
  $e = [string]$e
  if ($e -and $e -match '^[A-Za-z0-9 ._\-\(\)\*\?]{1,64}$') { $userExclude += $e }
}

# --- native ----------------------------------------------------------------
# Constants verified against phnt ntexapi.h (winsubsystem SYSTEM_INFORMATION_CLASS):
#   SystemMemoryListInformation       = 80  (s: SYSTEM_MEMORY_LIST_COMMAND, requires SeProfileSingleProcessPrivilege)
#   SystemFileCacheInformationEx      = 81  (s: SYSTEM_FILECACHE_INFORMATION, requires SeIncreaseQuotaPrivilege)
#   SystemCombinePhysicalMemoryInformation = 130 (s: MEMORY_COMBINE_INFORMATION_EX, Handle=0 => all processes)
#   SystemRegistryReconciliationInformation = 155 (s: NULL, requires admin; flushes registry hives)
# SYSTEM_MEMORY_LIST_COMMAND: 2=EmptyWorkingSets 3=FlushModifiedList 4=PurgeStandbyList 5=PurgeLowPriorityStandbyList
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MemReliefV2 {
  [StructLayout(LayoutKind.Sequential)]
  public struct MEMORYSTATUSEX {
    public uint dwLength; public uint dwMemoryLoad;
    public ulong ullTotalPhys; public ulong ullAvailPhys;
    public ulong ullTotalPageFile; public ulong ullAvailPageFile;
    public ulong ullTotalVirtual; public ulong ullAvailVirtual;
    public ulong ullAvailExtendedVirtual;
  }
  [DllImport("kernel32.dll", SetLastError = true)]
  public static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX m);

  // query class 80: page counters; set class 80: command codes. v1 used 78 = WRONG (STATUS_INVALID_INFO_CLASS).
  public const int SystemMemoryListInformation = 80;
  public const int SystemFileCacheInformationEx = 81;
  public const int SystemCombinePhysicalMemoryInformation = 130;
  public const int SystemRegistryReconciliationInformation = 155;

  [StructLayout(LayoutKind.Sequential)]
  public struct SYSTEM_MEMORY_LIST_INFORMATION {
    public UIntPtr ZeroPageCount, FreePageCount, ModifiedPageCount, ModifiedNoWritePageCount, BadPageCount;
    [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)] public UIntPtr[] PageCountByPriority;
    [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)] public UIntPtr[] RepurposedPagesByPriority;
    public UIntPtr ModifiedPageCountPageFile;
  }

  [StructLayout(LayoutKind.Sequential)]
  public struct SYSTEM_FILECACHE_INFORMATION {
    public UIntPtr CurrentSize, PeakSize;
    public uint PageFaultCount;
    public UIntPtr MinimumWorkingSet, MaximumWorkingSet;
    public UIntPtr CurrentSizeIncludingTransitionInPages, PeakSizeIncludingTransitionInPages;
    public uint TransitionRePurposeCount;
    public uint Flags;
  }

  [StructLayout(LayoutKind.Sequential)]
  public struct MEMORY_COMBINE_INFORMATION_EX {
    public IntPtr Handle;
    public UIntPtr PagesCombined;
    public uint Flags;
  }

  [DllImport("ntdll.dll")]
  public static extern int NtSetSystemInformation(int infoClass, ref int buffer, int length);
  [DllImport("ntdll.dll")]
  public static extern int NtSetSystemInformation(int infoClass, IntPtr buffer, int length);
  [DllImport("ntdll.dll")]
  public static extern int NtQuerySystemInformation(int infoClass, IntPtr buffer, int length, IntPtr returnLength);

  // generic struct set-call via IntPtr (no generic extern => compiles on any Add-Type)
  public static int SetStructured<T>(int infoClass, T s) where T : struct {
    int size = Marshal.SizeOf(typeof(T));
    IntPtr buf = Marshal.AllocHGlobal(size);
    try {
      Marshal.StructureToPtr(s, buf, false);
      return NtSetSystemInformation(infoClass, buf, size);
    } finally { Marshal.FreeHGlobal(buf); }
  }

  public static string SetMemoryListCommand(int cmd) {
    int c = cmd;
    int st = NtSetSystemInformation(SystemMemoryListInformation, ref c, 4);
    if (st == 0) return null;
    return "ntstatus 0x" + ((uint)st).ToString("X8");
  }

  // Mem Reduct: set system cache working-set bounds to MAXSIZE_T => cache pages become trimmable.
  static T Query<T>(int infoClass) {
    int size = Marshal.SizeOf(typeof(T));
    IntPtr buf = Marshal.AllocHGlobal(size);
    try {
      int st = NtQuerySystemInformation(infoClass, buf, size, IntPtr.Zero);
      if (st != 0) throw new System.ComponentModel.Win32Exception(unchecked((int)(uint)st));
      return (T)Marshal.PtrToStructure(buf, typeof(T));
    } finally { Marshal.FreeHGlobal(buf); }
  }

  public static string QueryMemList(out double zeroMb, out double modifiedMb, out double standbyMb) {
    zeroMb = -1; modifiedMb = -1; standbyMb = -1;
    try {
      SYSTEM_MEMORY_LIST_INFORMATION m = Query<SYSTEM_MEMORY_LIST_INFORMATION>(SystemMemoryListInformation);
      zeroMb = (double)m.ZeroPageCount.ToUInt64() * 4096 / 1048576.0;
      modifiedMb = (double)m.ModifiedPageCount.ToUInt64() * 4096 / 1048576.0;
      ulong pri = 0;
      if (m.PageCountByPriority != null) foreach (UIntPtr p in m.PageCountByPriority) if (p != UIntPtr.Zero) pri += p.ToUInt64();
      standbyMb = (double)pri * 4096 / 1048576.0;
      return null;
    } catch (Exception e) { return e.Message; }
  }

  public static string GetFileCacheMb(out double cacheMb) {
    cacheMb = -1;
    try {
      SYSTEM_FILECACHE_INFORMATION fc = Query<SYSTEM_FILECACHE_INFORMATION>(SystemFileCacheInformationEx);
      cacheMb = (double)fc.CurrentSize.ToUInt64() / 1048576.0;
      return null;
    } catch (Exception e) { return e.Message; }
  }

  public static string SetFileCacheUnbounded() {
    SYSTEM_FILECACHE_INFORMATION fc = new SYSTEM_FILECACHE_INFORMATION();
    fc.MinimumWorkingSet = new UIntPtr(unchecked((ulong)(-1)));
    fc.MaximumWorkingSet = new UIntPtr(unchecked((ulong)(-1)));
    int st = SetStructured(SystemFileCacheInformationEx, fc);
    if (st == 0) return null;
    return "ntstatus 0x" + ((uint)st).ToString("X8");
  }

  public static string FlushRegistryCache() {
    int st = NtSetSystemInformation(SystemRegistryReconciliationInformation, IntPtr.Zero, 0);
    if (st == 0) return null;
    return "ntstatus 0x" + ((uint)st).ToString("X8");
  }

  // Mem Reduct/WinMemClean: page combining, Handle=0 => all processes. Returns pages combined.
  public static string CombinePages(out double combinedMb) {
    combinedMb = 0;
    MEMORY_COMBINE_INFORMATION_EX mc = new MEMORY_COMBINE_INFORMATION_EX();
    mc.Handle = IntPtr.Zero; mc.PagesCombined = UIntPtr.Zero; mc.Flags = 0;
    int st = SetStructured(SystemCombinePhysicalMemoryInformation, mc);
    if (st != 0) return "ntstatus 0x" + ((uint)st).ToString("X8");
    combinedMb = (double)mc.PagesCombined.ToUInt64() * 4096 / 1048576.0;
    return null;
  }

  [DllImport("kernel32.dll", SetLastError = true)]
  public static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll")]
  public static extern bool CloseHandle(IntPtr h);

  [DllImport("kernel32.dll", EntryPoint = "K32EmptyWorkingSet", SetLastError = true)]
  public static extern bool K32EmptyWorkingSet(IntPtr hProcess);

  [DllImport("user32.dll")]
  public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")]
  public static extern int GetWindowThreadProcessId(IntPtr hWnd, out int pid);

  [StructLayout(LayoutKind.Sequential)] struct LUID { public uint Low; public int High; }
  [StructLayout(LayoutKind.Sequential)] struct LUID_ATTR { public LUID Luid; public uint Attr; }
  [StructLayout(LayoutKind.Sequential)] struct TOKEN_PRIVILEGES { public uint Count; public LUID_ATTR Privil; }

  [DllImport("advapi32.dll", SetLastError = true)]
  static extern bool OpenProcessToken(IntPtr procToken, uint access, out IntPtr token);
  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern bool LookupPrivilegeValueW(string sysName, string name, out LUID luid);
  [DllImport("advapi32.dll", SetLastError = true)]
  static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TOKEN_PRIVILEGES newState, int bufLen, IntPtr prev, IntPtr retLen);

  public static bool EnablePrivilege(string name) {
    IntPtr tok;
    if (!OpenProcessToken(System.Diagnostics.Process.GetCurrentProcess().Handle, 0x28, out tok)) return false;
    LUID luid;
    if (!LookupPrivilegeValueW(null, name, out luid)) { CloseHandle(tok); return false; }
    TOKEN_PRIVILEGES tp = new TOKEN_PRIVILEGES();
    tp.Count = 1; tp.Privil.Luid = luid; tp.Privil.Attr = 2; // SE_PRIVILEGE_ENABLED
    bool ok = AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
    int err = Marshal.GetLastWin32Error(); // ERROR_NOT_ALL_ASSIGNED(1300) => not granted
    CloseHandle(tok);
    return ok && err == 0;
  }

  public static double FreePhysMb() {
    MEMORYSTATUSEX m = new MEMORYSTATUSEX();
    m.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
    if (!GlobalMemoryStatusEx(ref m)) return -1;
    return Math.Round(m.ullAvailPhys / 1048576.0, 1);
  }

  public static int ForegroundPid() {
    IntPtr w = GetForegroundWindow();
    if (w == IntPtr.Zero) return -1;
    int pid; GetWindowThreadProcessId(w, out pid);
    return pid;
  }

  public static string TrimProcess(int pid) {
    int lastErr = 0;
    // Some processes deny QUERY_LIMITED_INFORMATION etc. via their security
    // descriptor; full PROCESS_ALL_ACCESS often still succeeds even for
    // same-user processes without elevation. Try broad -> narrow.
    uint[] masks = { 0x1F0FFF, 0x1000, 0x0400, 0x0800 };
    foreach (uint acc in masks) {
      IntPtr h = OpenProcess(acc, false, pid);
      if (h == IntPtr.Zero) { lastErr = Marshal.GetLastWin32Error(); continue; }
      try {
        if (K32EmptyWorkingSet(h)) return null; // success
        lastErr = Marshal.GetLastWin32Error();
        if (lastErr != 5) return "EmptyWorkingSet error " + lastErr; // 5=ACCESS_DENIED, try next mask
      } finally { CloseHandle(h); }
    }
    return "access denied (last err " + lastErr + ")";
  }
}
'@

# --- privileges (granted only if we run elevated / SYSTEM) ------------------
[void][MemReliefV2]::EnablePrivilege('SeIncreaseQuotaPrivilege')
$elevated = [MemReliefV2]::EnablePrivilege('SeProfileSingleProcessPrivilege')

# --- status mode (UI infographic): read-only snapshot, no cleanup ------------
if ($Status) {
  $totalMb = [math]::Round(((Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).TotalPhysicalMemory) / 1MB, 0)
  $freeMb = [MemReliefV2]::FreePhysMb()
  $sZ = -1; $sM = -1; $sS = -1; $sC = -1
  [void][MemReliefV2]::QueryMemList([ref]$sZ, [ref]$sM, [ref]$sS)
  [void][MemReliefV2]::GetFileCacheMb([ref]$sC)
  $taskInstalled = $false
  try {
    & schtasks.exe /Query /TN OpenCodeMemRelief 2>$null | Out-Null
    $taskInstalled = ($LASTEXITCODE -eq 0)
  } catch {}
  $lastJob = $null
  try {
    $lf = Get-ChildItem -LiteralPath $resultsDir -Filter 'last-job.json' -ErrorAction SilentlyContinue
    if ($lf) { $lastJob = (Get-Content -LiteralPath $lf.FullName -Raw | ConvertFrom-Json) }
  } catch {}
  $top5 = @(Get-Process -ErrorAction SilentlyContinue | Sort-Object WorkingSet64 -Descending | Select-Object -First 6 | ForEach-Object {
    @{ name = $_.ProcessName; ws_mb = [math]::Round($_.WorkingSet64 / 1MB, 0) }
  })
  Write-Output (@{
    ts = (Get-Date -Format 'o')
    ok = $true
    status = $true
    total_mb = [int]$totalMb
    free_mb = $freeMb
    used_mb = [math]::Round($totalMb - $freeMb, 1)
    standby_mb = [math]::Round($sS, 0)
    modified_mb = [math]::Round($sM, 0)
    zero_mb = [math]::Round($sZ, 0)
    filecache_mb = [math]::Round($sC, 0)
    task_installed = $taskInstalled
    last_job = $lastJob
    top = $top5
  } | ConvertTo-Json -Depth 5)
  exit 0
}

$freeBefore = [MemReliefV2]::FreePhysMb()
$zmB = -1; $mmB = -1; $smB = -1; $cmB = -1
[void][MemReliefV2]::QueryMemList([ref]$zmB, [ref]$mmB, [ref]$smB)
[void][MemReliefV2]::GetFileCacheMb([ref]$cmB)
$ops = @()

function Add-Op([string]$name, $err) {
  if ($null -eq $err) { $script:ops += @{ name = $name; status = 'ok' } }
  else { $script:ops += @{ name = $name; status = [string]$err } }
}

# --- cache ops (Mem Reduct order; need privileges) ---------------------------
$planned = @('workingsets_global','flush_modified_list','purge_lowpriority_standby','purge_standby_full','trim_file_cache','registry_reconciliation','combine_pages')
if ($dry) {
  # enumerate what WOULD run regardless of rights, so dry_run is informative either way
  foreach ($n in $planned) {
    if ($n -eq 'purge_standby_full' -and $mode -ne 'deep') { continue }
    $ops += @{ name = $n; status = $(if ($elevated) { 'dry_run' } else { 'dry_run: needs privileges (SYSTEM task)' }) }
  }
} elseif ($elevated) {
  # order follows Mem Reduct _app_memoryclean: working sets -> modified -> standby -> file cache ->
  # registry reconciliation -> page combining. Full standby purge is 'risky tier' (ISLC lesson):
  # low-priority purge runs always, full purge only in deep mode.
  if ($mode -eq 'deep') { Add-Op 'workingsets_global' ([MemReliefV2]::SetMemoryListCommand(2)) }  # MemoryEmptyWorkingSets
  Add-Op 'flush_modified_list'        ([MemReliefV2]::SetMemoryListCommand(3))
  Add-Op 'purge_lowpriority_standby'  ([MemReliefV2]::SetMemoryListCommand(5))
  if ($mode -eq 'deep') { Add-Op 'purge_standby_full' ([MemReliefV2]::SetMemoryListCommand(4)) }
  Add-Op 'trim_file_cache'            ([MemReliefV2]::SetFileCacheUnbounded())
  Add-Op 'registry_reconciliation'    ([MemReliefV2]::FlushRegistryCache())
  $combMb = 0.0
  $e = [MemReliefV2]::CombinePages([ref]$combMb)
  if ($null -eq $e) { $ops += @{ name = 'combine_pages'; status = 'ok'; combined_mb = [math]::Round($combMb, 1) } }
  else { $ops += @{ name = 'combine_pages'; status = $e } }
} else {
  $ops += @{ name = 'cache_ops'; status = 'skipped: no privileges (install OpenCodeMemRelief task, see install-task.ps1)' }
}

# --- per-process working-set trim (deep mode) --------------------------------
$scanned = 0; $skippedProtected = 0; $failedAccess = 0
$trimmed = @(); $trimSavedMb = 0.0
$doTrim = ($mode -eq 'deep')
if ($doTrim) {
  $MIN_WS = 20MB
  $protected = @(
    'System', 'Idle', 'Registry', 'Memory Compression', 'Secure System',
    'csrss', 'wininit', 'winlogon', 'services', 'lsass', 'smss', 'svchost', 'fontdrvhost',
    'dwm',                            # compositor: trim = brief screen stall
    'explorer',                       # UI repaint
    'llama-server', 'sd-server', 'whisper-server',   # local model servers
    'node', 'opencode', 'OpenCode', 'opencode-cli'   # OpenCode itself
  ) + $userExclude
  $fgPid = [MemReliefV2]::ForegroundPid()
  foreach ($p in (Get-Process)) {
    if ($p.Id -eq 0 -or $p.Id -eq 4 -or $p.Id -eq $PID) { continue }
    $scanned++
    $name = $p.ProcessName
    $prot = ($fgPid -ne -1 -and $p.Id -eq $fgPid)
    if (-not $prot) { foreach ($pat in $protected) { if ($name -like $pat) { $prot = $true; break } } }
    if ($prot) { $skippedProtected++; continue }
    try { $wsBefore = $p.WorkingSet64 } catch { $skippedProtected++; continue }
    if ($wsBefore -lt $MIN_WS) { $skippedProtected++; continue }
    if ($dry) {
      $trimmed += @{ name = $name; pid = $p.Id; ws_mb = [math]::Round($wsBefore / 1MB, 1); saved_mb = $null }
      continue
    }
    try { $errText = [MemReliefV2]::TrimProcess($p.Id) } catch { $failedAccess++; continue }
    if ($null -ne $errText) { $failedAccess++; continue }
    try { $wsAfter = (Get-Process -Id $p.Id -ErrorAction SilentlyContinue).WorkingSet64 } catch { $wsAfter = 0 }
    $saved = [math]::Max(0, $wsBefore - $wsAfter)
    $trimSavedMb += $saved
    $trimmed += @{ name = $name; pid = $p.Id; ws_mb = [math]::Round($wsBefore / 1MB, 1); saved_mb = [math]::Round($saved / 1MB, 1) }
  }
  $trimSavedMb = [math]::Round($trimSavedMb / 1MB, 1)
}

Start-Sleep -Milliseconds 400
$freeAfter = [MemReliefV2]::FreePhysMb()
$zM2 = -1; $mM2 = -1; $sM2 = -1; $cM2 = -1
[void][MemReliefV2]::QueryMemList([ref]$zM2, [ref]$mM2, [ref]$sM2)
[void][MemReliefV2]::GetFileCacheMb([ref]$cM2)

$top = @($trimmed | Sort-Object { if ($null -ne $_.saved_mb) { $_.saved_mb } else { $_.ws_mb } } -Descending | Select-Object -First 30)

$report = [ordered]@{
  ts             = (Get-Date -Format 'o')
  job_id         = $jobId
  mode           = $mode
  dry_run        = $dry
  elevated       = [bool]$elevated
  via_task       = ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -eq 'S-1-5-18')
  free_before_mb = $freeBefore
  free_after_mb  = $freeAfter
  freed_mb       = [math]::Round($freeAfter - $freeBefore, 1)
  cache_mb       = [ordered]@{
    standby_before_mb  = [math]::Round($smB, 1);  standby_after_mb  = [math]::Round($sM2, 1)
    modified_before_mb = [math]::Round($mmB, 1);  modified_after_mb = [math]::Round($mM2, 1)
    zero_before_mb     = [math]::Round($zmB, 1);  zero_after_mb     = [math]::Round($zM2, 1)
    filecache_before_mb = [math]::Round($cmB, 1); filecache_after_mb = [math]::Round($cM2, 1)
  }
  ops            = $ops
  procs          = @{
    scanned           = $scanned
    skipped_protected = $skippedProtected
    trimmed_count     = $trimmed.Count
    failed_access     = $failedAccess
    trim_saved_mb     = $trimSavedMb
  }
  top            = $top
}
if (-not $elevated -and $mode -eq 'safe') { $report.hint = 'For full safe mode install the SYSTEM task: run install-task.ps1 as administrator.' }

Write-Report $outFile $report
if (-not $dry) {
  try {
    [IO.File]::WriteAllText((Join-Path $resultsDir 'last-job.json'), ($report | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
  } catch {}
}
