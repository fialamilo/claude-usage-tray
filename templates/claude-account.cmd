@echo off
setlocal
rem Spusti Claude Code pod dalsim uctem. Ucet urcuje NAZEV tohoto souboru:
rem claude1.cmd -> %USERPROFILE%\.claude1 (vlastni prihlaseni, nastaveni i historie).
set "CLAUDE_CONFIG_DIR=%USERPROFILE%\.%~n0"

rem 1) Claude Code stazeny desktopovou aplikaci; naposledy stazena verze vyhrava.
set "CLAUDE_EXE="
for /d %%p in ("%LOCALAPPDATA%\Claude-Data\claude_*") do (
  for /f "delims=" %%v in ('dir /b /ad /o:d "%%p\claude-code" 2^>nul') do (
    for /f "delims=" %%f in ('dir /b /s "%%p\claude-code\%%v\claude.exe" 2^>nul') do set "CLAUDE_EXE=%%f"
  )
)
if not "%CLAUDE_EXE%"=="" goto run

rem 2) Samostatne nainstalovane CLI z PATH.
where claude >nul 2>nul || (
  echo CHYBA: Claude Code nenalezen - ani v desktopove aplikaci, ani v PATH.
  exit /b 1
)
call claude %*
exit /b %ERRORLEVEL%

:run
"%CLAUDE_EXE%" %*
exit /b %ERRORLEVEL%
