@echo off
setlocal
cd /d "%~dp0"
set "ALIGNMENT_PWSH=%~dp0tools\powershell-7.4.18-win-x64\pwsh.exe"
if not exist "%ALIGNMENT_PWSH%" (
    echo Missing project PowerShell 7.4.18: "%ALIGNMENT_PWSH%"
    exit /b 1
)
"%ALIGNMENT_PWSH%" -NoLogo -NoProfile -Command "if ($PSVersionTable.PSVersion.ToString() -ne '7.4.18') { exit 1 }"
if errorlevel 1 exit /b 1

set "PS_SCRIPT=%~dp0convert_ebook_to_txt.ps1"
if not exist "%PS_SCRIPT%" (
    echo Missing script: "%PS_SCRIPT%"
    pause
    exit /b 1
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
