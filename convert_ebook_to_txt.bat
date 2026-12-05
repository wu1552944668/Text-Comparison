@echo off
setlocal
cd /d "%~dp0"
set "ALIGNMENT_PWSH=%~dp0tools\powershell-7.4.18-win-x64\pwsh.exe"
if not exist "%ALIGNMENT_PWSH%" goto :find_system_pwsh
"%ALIGNMENT_PWSH%" -NoLogo -NoProfile -Command "if ($PSVersionTable.PSVersion.ToString() -ne '7.4.18') { exit 1 }"
if errorlevel 1 (
    echo Portable PowerShell version mismatch: expected 7.4.18 at "%ALIGNMENT_PWSH%"
    goto :failed
)
goto :pwsh_ready

:find_system_pwsh
set "SYSTEM_PWSH="
for /f "delims=" %%I in ('where pwsh.exe 2^>nul') do if not defined SYSTEM_PWSH set "SYSTEM_PWSH=%%I"
if not defined SYSTEM_PWSH (
    echo Missing PowerShell 7.4+: neither "%ALIGNMENT_PWSH%" nor pwsh.exe on PATH was found.
    echo Install PowerShell 7.4 LTS or extract the portable runtime into tools\powershell-7.4.18-win-x64\.
    goto :failed
)
set "ALIGNMENT_PWSH=%SYSTEM_PWSH%"
"%ALIGNMENT_PWSH%" -NoLogo -NoProfile -Command "if ($PSVersionTable.PSVersion -lt [version]'7.4.0') { exit 1 }"
if errorlevel 1 (
    echo PowerShell 7.4+ is required. Found an older pwsh at "%ALIGNMENT_PWSH%".
    goto :failed
)

:pwsh_ready

set "PS_SCRIPT=%~dp0convert_ebook_to_txt.ps1"
if not exist "%PS_SCRIPT%" (
    echo Missing script: "%PS_SCRIPT%"
    goto :failed
)

if "%~1"=="" (
    "%ALIGNMENT_PWSH%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%"
) else (
    "%ALIGNMENT_PWSH%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" %*
)

set "EXIT_CODE=%ERRORLEVEL%"
echo.
if "%EXIT_CODE%"=="0" (
    echo Done.
) else (
    echo Failed with exit code %EXIT_CODE%.
)
echo.
if not defined ALIGNMENT_NO_PAUSE pause
exit /b %EXIT_CODE%

:failed
echo.
if not defined ALIGNMENT_NO_PAUSE pause
exit /b 1
