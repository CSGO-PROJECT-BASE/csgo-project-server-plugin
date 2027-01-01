@echo off
rem ===========================================================================
rem  Honour duels - get the multi 1v1 arena maps from the Steam Workshop
rem
rem  Double-click it. It uses the steamcmd tool in the Ghost Hunt folder (or
rem  downloads it into a "steamcmd" folder next to this file the first time),
rem  logs in with your Steam account, downloads the arena maps, and puts the
rem  .bsp files in csgo\maps next to this file.
rem
rem  The maps (each is several small walled-off arenas in one map):
rem    2081820539  am_valve: every official Valve 1v1 map as its own arena
rem    628596514   am_asgard: up to 16 arenas
rem    658601857   Multi-1vs1 Overpass
rem
rem  Then run Set-Up-Duel-Server.bat in the plugin folder: it sends them to
rem  server 3 and to the download web server for players.
rem ===========================================================================
setlocal EnableExtensions
cd /d "%~dp0"

set "SC=%~dp0..\ghost hunt plugin\steamcmd"
if not exist "%SC%\steamcmd.exe" set "SC=%~dp0steamcmd"
set "MAPS=%~dp0csgo\maps"

if not exist "%SC%\steamcmd.exe" (
    echo Getting steamcmd from Valve, only needed the first time...
    mkdir "%SC%" 2>nul
    curl.exe -L -s -o "%SC%\steamcmd.zip" https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip
    if errorlevel 1 goto failed
    tar.exe -xf "%SC%\steamcmd.zip" -C "%SC%"
    if errorlevel 1 goto failed
    del /q "%SC%\steamcmd.zip"
)

echo.
echo Steam needs you to log in to download Workshop maps.
echo Type your Steam login name. It will then ask for your password and,
echo if you have it on, your Steam Guard code. These only go to Steam.
echo.
set "STEAMUSER="
set /p "STEAMUSER=Steam login name: "
if not defined STEAMUSER goto failed

"%SC%\steamcmd.exe" +login %STEAMUSER% ^
  +workshop_download_item 730 2081820539 ^
  +workshop_download_item 730 628596514 ^
  +workshop_download_item 730 658601857 ^
  +quit

echo.
echo Putting the maps in csgo\maps:
mkdir "%MAPS%" 2>nul
set "GOTANY="
call :grab 2081820539
call :grab 628596514
call :grab 658601857
if not defined GOTANY goto none
echo.
echo Done. The maps are in:
echo   %MAPS%
dir /b "%MAPS%\*.bsp" 2>nul
echo.
echo Next: run Set-Up-Duel-Server.bat in the plugin folder. Also copy the same
echo .bsp files into C:\CSGO Project\csgo\maps so the launcher download
echo gives players the maps before they ever join.
echo.
pause
exit /b 0

:grab
rem %1 = Workshop number
set "D=%SC%\steamapps\workshop\content\730\%1"
set "GOT="
if not exist "%D%" (
    echo   %1: not downloaded. Steam said why in the lines above.
    goto :eof
)
pushd "%D%"
for %%F in (*.bsp) do (
    copy /y "%%F" "%MAPS%\" >nul
    echo   %%~nxF
    set "GOT=1"
)
rem Old Workshop maps come as a .bin file that is really a zip holding the .bsp
if not defined GOT for %%F in (*.bin) do (
    tar.exe -xf "%%F" -C "%MAPS%"
    for /f "delims=" %%N in ('tar.exe -tf "%%F"') do echo   %%~nxN
    set "GOT=1"
)
popd
if not defined GOT echo   %1: downloaded, but no map file was found in %D%
if defined GOT set "GOTANY=1"
goto :eof

:none
echo.
echo No maps were downloaded. If it said Invalid Password, run this again and
echo type the password slowly, nothing shows on screen while you type it.
echo If it said the item was not found, that Workshop map has been taken down:
echo any other multi 1v1 "am_" map works too, put its .bsp in csgo\maps.
echo.
pause
exit /b 1

:failed
echo.
echo Something went wrong. The lines above say what.
echo.
pause
exit /b 1
