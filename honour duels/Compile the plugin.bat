@echo off
rem Compiles the Honour Duels plugin with the SourceMod 1.12 compiler in the
rem plugin folder, into csgo\addons\sourcemod\plugins\honour_duels.smx next
rem to this file. Keeps the window open so any errors can be read, and saves
rem everything it printed to compile-log.txt.
cd /d "%~dp0"
set "SM=%~dp0..\plugin\sourcemod-1.12.0-git7246-windows\addons\sourcemod\scripting"
set "SRC=%~dp0csgo\addons\sourcemod\scripting\honour_duels.sp"
set "OUT=%~dp0csgo\addons\sourcemod\plugins\honour_duels.smx"
if not exist "%SM%\spcomp.exe" (
    echo The SourceMod compiler is missing:
    echo   %SM%\spcomp.exe
    pause
    exit /b 1
)
"%SM%\spcomp.exe" -i "%SM%\include" "%SRC%" -o "%OUT%" > "%~dp0compile-log.txt" 2>&1
set "RESULT=%ERRORLEVEL%"
type "%~dp0compile-log.txt"
echo.
if "%RESULT%"=="0" (
    echo Compiled: %OUT%
) else (
    echo It did not compile. The lines above say where.
)
echo.
pause
