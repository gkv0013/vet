@echo off
setlocal EnableExtensions DisableDelayedExpansion
title Veterinary Workspace
set "VET_ROOT=%~dp0"
if not exist "%VET_ROOT%scripts\start_docker.py" set "VET_ROOT=%USERPROFILE%\Music\Veterinary\"
if not exist "%VET_ROOT%scripts\start_docker.py" goto missing
if not exist "%VET_ROOT%scripts\configure_demo.py" goto missing
if not exist "%VET_ROOT%compose.yaml" goto missing
pushd "%VET_ROOT%" || goto missing

echo Veterinary Workspace
echo Project folder is "%CD%"
set "VET_PY=py -3"
%VET_PY% -B -c "import sys; sys.exit(sys.version_info[:2] < (3,10))" >nul 2>&1
if not errorlevel 1 goto python_ready
set "VET_PY=python"
%VET_PY% -B -c "import sys; sys.exit(sys.version_info[:2] < (3,10))" >nul 2>&1
if not errorlevel 1 goto python_ready
echo Install Python 3.10 or later with the Python launcher and try again.
goto failed

:python_ready
if /i "%~1"=="--help" goto help
if /i "%~1"=="-h" goto help
echo [1/4] Checking Docker Desktop...
where docker >nul 2>&1
if errorlevel 1 (
    echo Install Docker Desktop and open it once before running this launcher.
    goto failed
)
call docker info --format "{{.OSType}}" >nul 2>&1
if not errorlevel 1 goto engine_ready
echo Starting Docker Desktop. This can take up to three minutes...
call docker desktop start --timeout 180
call docker info --format "{{.OSType}}" >nul
if errorlevel 1 (
    echo Cannot reach Docker. Open Docker Desktop, wait for the Linux engine
    echo to start and check Docker access for your Windows account.
    goto failed
)

:engine_ready
echo [2/4] Preparing the local demo and preserving your existing settings...
%VET_PY% -B scripts\configure_demo.py --quiet --add-keys
if errorlevel 1 (
    echo Check that your Windows account can write the demo configuration.
    goto failed
)
echo [3/4] Rebuilding and checking Veterinary Workspace...
%VET_PY% -B scripts\start_docker.py --wait 180 %*
if errorlevel 1 goto failed
echo [4/4] Opening Veterinary Workspace...
%VET_PY% -B -c "import os; from scripts.start_docker import configure; url = configure().base_url.replace('127.0.0.1','localhost') + '/today'; os.startfile(url)"
if errorlevel 1 (
    echo The app is ready. Open the Ready address printed above in your browser.
    popd
    pause
    exit /b 0
)
popd
exit /b 0

:help
%VET_PY% -B scripts\start_docker.py --help
popd
exit /b 0

:failed
popd
echo Startup stopped. See the message above.
pause
exit /b 1

:missing
echo Cannot find Veterinary Workspace. Place this launcher beside compose.yaml
echo in the Veterinary project folder and try again.
pause
exit /b 1
