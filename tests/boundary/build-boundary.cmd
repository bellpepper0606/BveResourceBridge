@echo off
rem Builds boundary_probe.exe (x86) for the DrawIndexedPrimitiveUP MinIndex-fix
rem boundary tests. Output stays inside this directory.
setlocal
cd /d "%~dp0"
set "vs="
set "PATH=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer;%PATH%"
for /f "tokens=*" %%D in ('vswhere -latest -version "[17,18)" -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath') do set "vs=%%D"
if not defined vs exit /b 3
call "%vs%\VC\Auxiliary\Build\vcvarsall.bat" x86 || exit /b 1
cl /nologo /utf-8 /O2 /W3 boundary_probe.cpp /Fe:boundary_probe.exe /link d3d9.lib user32.lib gdi32.lib || exit /b 1
if not exist boundary_probe.exe exit /b 4
exit /b 0