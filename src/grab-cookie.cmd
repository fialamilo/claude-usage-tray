@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

echo(
echo === Odber session cookie pro Claude Usage tray ===
echo(
echo DULEZITE: aplikace Claude musi byt ZAVRENA (jinak je cookie databaze zamcena).
echo(
pause

set "NODE=node"
where node >nul 2>nul || set "NODE=%SystemDrive%\nvm4w\nodejs\node.exe"

"%NODE%" --no-warnings "%~dp0usage-cookie-grab.js"
set RC=%ERRORLEVEL%

echo(
if "%RC%"=="0" (
  echo Hotovo. Cookie ulozena, endpoint overen. Aplikaci muzes zase spustit.
) else (
  echo Odber se nezdaril ^(kod %RC%^). Viz hlaseni vyse.
)
echo(
pause
endlocal
