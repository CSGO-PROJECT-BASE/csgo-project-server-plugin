@echo off
rem Double-click this to compile the plugin on its own, without deploying or
rem cutting a release. It runs the SourceMod compiler that ships in this
rem folder, writes the result straight over the plugin the deploy scripts
rem pick up, keeps this window open so you can read any errors, and saves
rem everything it printed to compile-log.txt next to it.
cd /d "%~dp0"
echo.
echo CS:GO Project compile
echo ------------------------
echo.
set "SPCOMP=%~dp0sourcemod-1.12.0-git7246-windows\addons\sourcemod\scripting\spcomp.exe"
set "SRC=%~dp0csgo-project\addons\sourcemod\scripting\csgo_project.sp"
set "OUT=%~dp0csgo-project\addons\sourcemod\plugins\csgo_project.smx"

if not exist "%SPCOMP%" (
    echo ERROR: the compiler is missing:
    echo   %SPCOMP%
    echo Unpack the SourceMod 1.12 Windows package into this folder and try again.
    echo.
    pause
    exit /b 1
)

"%SPCOMP%" -i "%~dp0sourcemod-1.12.0-git7246-windows\addons\sourcemod\scripting\include" -i "%~dp0csgo-project\addons\sourcemod\scripting" -i "%~dp0csgo-project\addons\sourcemod\scripting\include" "%SRC%" -o "%OUT%" > "%~dp0compile-log.txt" 2>&1
set "RESULT=%ERRORLEVEL%"
type "%~dp0compile-log.txt"
echo.
echo ---------------------------------------------------------------
if "%RESULT%"=="0" (
    echo Compiled. Updated:
    echo   csgo-project\addons\sourcemod\plugins\csgo_project.smx
    echo Now run Build-And-Deploy-To-Servers.bat to put it on the servers.
) else (
    echo COMPILE FAILED ^(exit code %RESULT%^). The errors are above and in
    echo compile-log.txt. Nothing was deployed.
)
echo ---------------------------------------------------------------
pause
