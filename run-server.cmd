@echo off
setlocal EnableExtensions
pushd "%~dp0" || exit /b 1

set "BIN=bin"
if not exist "%BIN%\zizzy-gamesv.exe" (
    echo Missing binaries under %BIN%\. Extract the release archive first.
    pause
    exit /b 1
)

if not exist "assets\BinData" (
    echo [warn] assets\BinData not found.
    echo        Game data is NOT bundled with this release.
    echo        Put your BinData into assets\BinData before starting.
    echo        See README "BinData Setup".
    echo.
    pause
)

"%BIN%\serve-all.exe" "%BIN%\zizzy-cfgsv.exe" "%BIN%\zizzy-loginsv.exe" "%BIN%\zizzy-gamesv.exe"
set "EXIT_CODE=%ERRORLEVEL%"
popd
exit /b %EXIT_CODE%
