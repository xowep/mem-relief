@echo off
rem ============================================================
rem  mem-relief installer - ONE-TIME setup. Double-click, accept UAC.
rem
rem  Why admin is needed ONCE: flushing standby/modified memory lists
rem  needs SeProfileSingleProcessPrivilege, which only an elevated
rem  token has. This registers scheduled task 'OpenCodeMemRelief'
rem  with highest privileges; afterwards the OpenCode plugin launches
rem  it WITHOUT any UAC prompt, forever.
rem
rem  Copies relief.ps1 + install-task.ps1 (sitting next to this file)
rem  into C:\Tools\mem-relief, then registers and verifies the task.
rem  Safe to re-run. Remove all: schtasks /Delete /TN OpenCodeMemRelief /F
rem  ASCII-only (cp866 consoles).
rem ============================================================
net session >nul 2>&1
if errorlevel 1 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs -Wait"
  exit /b
)
setlocal
set SRC=%~dp0
set BASE=C:\Tools\mem-relief

if not exist "%SRC%relief.ps1" (
  echo FAILED: relief.ps1 not found next to this launcher.
  pause & exit /b 1
)

echo [1/3] Creating %BASE% and copying scripts ...
if not exist "%BASE%\results" mkdir "%BASE%\results"
copy /Y "%SRC%relief.ps1" "%BASE%\relief.ps1" >nul
copy /Y "%SRC%install-task.ps1" "%BASE%\install-task.ps1" >nul

echo [2/3] Fixing ACLs + registering task ...
powershell -NoProfile -ExecutionPolicy Bypass -File "%BASE%\install-task.ps1"
if errorlevel 1 goto :fail

echo [3/3] Checking task is registered ...
schtasks /Query /TN OpenCodeMemRelief >nul 2>&1
if errorlevel 1 goto :fail
echo.
echo ============================================================
echo OK - done. The OpenCode pill and the free_memory tool now run
echo full-strength cleaning without any UAC prompts.
echo ============================================================
echo.
pause
exit /b 0

:fail
echo.
echo FAILED - leave this window open and check the output above.
pause
exit /b 1
