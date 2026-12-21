@echo off
rem Builds and runs qfix_unit4.exe (x64, MSVC, /MT) - the BveResourceBridge
rem shared-header unit regression (registry/query/presparam decision tables).
rem Output stays inside this directory. No real D3D9 runtime is used.
setlocal
cd /d "%~dp0"
set "vs="
set "PATH=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer;%PATH%"
for /f "tokens=*" %%D in ('vswhere -latest -version "[17,18)" -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath') do set "vs=%%D"
if not defined vs exit /b 3
call "%vs%\VC\Auxiliary\Build\vcvarsall.bat" x64 || exit /b 1
cl /nologo /utf-8 /O2 /W3 /MT qfix_unit4.cpp /Fe:qfix_unit4.exe /link d3d9.lib || exit /b 1
if not exist qfix_unit4.exe exit /b 4
qfix_unit4.exe
exit /b %ERRORLEVEL%