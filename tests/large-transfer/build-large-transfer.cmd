@echo off
rem Builds large_transfer.exe (x86). Artifacts go ONLY under the given builddir
rem (never into the suite directory; each run gets its own isolated build).
rem   usage: build-large-transfer.cmd ^<builddir^>
rem x86 target so the exe loads the same 32-bit d3d9.dll as the client path
rem (system d3d9.dll OR a bridge client copied next to the exe as d3d9.dll).
setlocal
cd /d "%~dp0" || exit /b 1
if "%~1"=="" (
  echo usage: build-large-transfer.cmd ^<builddir^>
  exit /b 6
)
set "BD=%~1"
set "vs="
set "PATH=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer;%PATH%"
for /f "tokens=*" %%D in ('vswhere -latest -version "[17,18)" -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath') do set "vs=%%D"
if not defined vs exit /b 3
if not exist "%BD%\obj" mkdir "%BD%\obj" || exit /b 2
if not exist "%BD%\bin" mkdir "%BD%\bin" || exit /b 2
call "%vs%\VC\Auxiliary\Build\vcvars32.bat" >nul || exit /b 4
cl /nologo /EHsc /W4 /O2 /MT /utf-8 /Fo"%BD%\obj\\" large_transfer.cpp /Fe:"%BD%\bin\large_transfer-x86.exe" /link d3d9.lib user32.lib gdi32.lib kernel32.lib || exit /b 5
exit /b 0
