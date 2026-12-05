@echo off
setlocal
cd /d "%~dp0"
set "ALIGNMENT_PWSH=%~dp0tools\powershell-7.4.18-win-x64\pwsh.exe"
if not exist "%ALIGNMENT_PWSH%" (
    echo Missing project PowerShell 7.4.18: "%ALIGNMENT_PWSH%"
    goto :failed
)
"%ALIGNMENT_PWSH%" -NoLogo -NoProfile -Command "if ($PSVersionTable.PSVersion.ToString() -ne '7.4.18') { exit 1 }"
if errorlevel 1 goto :failed

if not "%~1"=="" (
    "%ALIGNMENT_PWSH%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0prepare_new_book.ps1" %*
    goto :done
)

set /p "BOOK_ID=Book ID (letters/numbers/Chinese, no spaces): "
if "%BOOK_ID%"=="" (
    echo Book ID is required.
    goto :failed
)

set /p "KEEP_AFTERWORD=Include author afterword? [y/N]: "
set "EXTRA="
if /I "%KEEP_AFTERWORD%"=="Y" set "EXTRA=-IncludeAfterword"

"%ALIGNMENT_PWSH%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0prepare_new_book.ps1" -BookId "%BOOK_ID%" %EXTRA%

:done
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
