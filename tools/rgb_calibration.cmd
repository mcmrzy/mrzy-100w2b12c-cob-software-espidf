@echo off
setlocal
if defined IDF_PYTHON_ENV_PATH (
    "%IDF_PYTHON_ENV_PATH%\Scripts\python.exe" -c "import tkinter, serial" >nul 2>&1
    if not errorlevel 1 (
        set "CAL_PYTHON=%IDF_PYTHON_ENV_PATH%\Scripts\python.exe"
        goto launch
    )
)
for /d %%I in ("%USERPROFILE%\.espressif\python_env\idf*_env") do (
    "%%~fI\Scripts\python.exe" -c "import tkinter, serial" >nul 2>&1
    if not errorlevel 1 (
        set "CAL_PYTHON=%%~fI\Scripts\python.exe"
        goto launch
    )
)
py -3 -c "import tkinter, serial" >nul 2>&1
if errorlevel 1 (
    echo Python 3 with tkinter and pyserial was not found.
    echo Open an ESP-IDF environment or use a Python installation with those modules.
    pause
    exit /b 1
)
py -3 "%~dp0rgb_calibration.py" %*
goto finish

:launch
"%CAL_PYTHON%" "%~dp0rgb_calibration.py" %*

:finish
set "CAL_EXIT=%ERRORLEVEL%"
if not "%CAL_EXIT%"=="0" pause
exit /b %CAL_EXIT%
