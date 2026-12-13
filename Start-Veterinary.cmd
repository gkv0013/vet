@echo off
setlocal
pushd "%~dp0" || exit /b 1

where py >nul 2>nul
if not errorlevel 1 (
    py -3 scripts\start_docker.py %*
    goto finish
)

where python >nul 2>nul
if not errorlevel 1 (
    python scripts\start_docker.py %*
    goto finish
)

echo Python 3.10 or later was not found.
echo Install Python with its launcher or add Python to PATH, then run this file again.
set "VET_EXIT_CODE=1"
goto done

:finish
set "VET_EXIT_CODE=%ERRORLEVEL%"

:done
popd
echo.
if not "%VET_EXIT_CODE%"=="0" echo Startup or verification did not complete. Read the error above.
pause
exit /b %VET_EXIT_CODE%
