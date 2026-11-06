@echo off
setlocal enabledelayedexpansion

:: MyTube Build & Task Runner (Windows).  run_task.bat [task]   (no task = menu)
::
:: The Windows counterpart of run_task.sh, laid out like score-cut's. Builds
:: are --release on purpose: the yt-dlp bridge and playback behave
:: differently under a debug engine. Packs land in build\outputs, named like
:: the other platforms' artifacts (MyTube_<version>_windows_x64.zip / .msi).

cd /d "%~dp0"

:: This project is pinned to one Flutter version (FLUTTER_VERSION in
:: .github/workflows/ci.yml and release.yml, and run_task.sh); upgrade by
:: bumping them together. Warn at startup so a mismatched SDK is obvious
:: before a long build fails.
set "EXPECTED_FLUTTER_VERSION=3.47.7"
set "DETECTED_FLUTTER_VERSION="
for /f "tokens=2" %%v in ('flutter --version 2^>nul ^| findstr /b /c:"Flutter "') do (
    if not defined DETECTED_FLUTTER_VERSION set "DETECTED_FLUTTER_VERSION=%%v"
)
if not defined DETECTED_FLUTTER_VERSION (
    echo [^^!] Could not determine the Flutter version ^(is flutter on PATH?^).
)
if defined DETECTED_FLUTTER_VERSION if not "!DETECTED_FLUTTER_VERSION!"=="!EXPECTED_FLUTTER_VERSION!" (
    echo [^^!] Flutter !DETECTED_FLUTTER_VERSION! detected - project is pinned to !EXPECTED_FLUTTER_VERSION! ^(matches CI^).
    echo.
)

:: Turns DebugLogger on in a build that is otherwise a normal release one.
set "VERBOSE_DEFINE=--dart-define=MYTUBE_VERBOSE=true"

set "INTERACTIVE=1"
if not "%~1"=="" (
    set "INTERACTIVE=0"
    set "choice=%~1"
    call :Dispatch
    exit /b !errorlevel!
)

:Menu
cls
echo ==================================================
echo            MyTube Build ^& Task Runner
echo ==================================================
echo   1)  Build ^& Run (Release + verbose logging)
echo   1r) Build ^& Run (Release, final-user, quiet)
echo   2)  Clean (flutter clean ^& pub get)
echo   3)  Build Windows Release
echo   4)  Windows Pack (ZIP, MSI when WiX is installed)
echo   q)  Quit
echo.
set "choice="
set /p choice="Select a task (1, 1r, 2-4 or q): "

call :Dispatch
set "TASK_STATUS=!errorlevel!"
if "!TASK_STATUS!"=="2" exit /b 0
if not "!TASK_STATUS!"=="0" echo Task failed with exit code !TASK_STATUS!.
pause
goto Menu

:Dispatch
if /i "%choice%"=="1" (
    call :RunVerbose
    exit /b !errorlevel!
)
if /i "%choice%"=="run" (
    call :RunVerbose
    exit /b !errorlevel!
)
if /i "%choice%"=="release" (
    call :RunVerbose
    exit /b !errorlevel!
)
if /i "%choice%"=="1r" (
    call :RunFinal
    exit /b !errorlevel!
)
if /i "%choice%"=="final" (
    call :RunFinal
    exit /b !errorlevel!
)
if /i "%choice%"=="2" (
    call :Clean
    exit /b !errorlevel!
)
if /i "%choice%"=="clean" (
    call :Clean
    exit /b !errorlevel!
)
if /i "%choice%"=="3" (
    call :BuildRelease
    exit /b !errorlevel!
)
if /i "%choice%"=="build" (
    call :BuildRelease
    exit /b !errorlevel!
)
if /i "%choice%"=="windows" (
    call :BuildRelease
    exit /b !errorlevel!
)
if /i "%choice%"=="4" (
    call :PackWindows
    exit /b !errorlevel!
)
if /i "%choice%"=="pack" (
    call :PackWindows
    exit /b !errorlevel!
)
if /i "%choice%"=="package" (
    call :PackWindows
    exit /b !errorlevel!
)
if /i "%choice%"=="q" exit /b 2
if /i "%choice%"=="quit" exit /b 2
if /i "%choice%"=="exit" exit /b 2

echo Invalid selection: %choice%
exit /b 1

:RunVerbose
call :CheckFlutter
if errorlevel 1 exit /b 1
echo --- BUILDING ^& RUNNING WINDOWS (RELEASE + VERBOSE LOGGING) ---
call :ResetIconFonts
call flutter run -d windows --release %VERBOSE_DEFINE%
if errorlevel 1 (
    echo Build or run failed.
    exit /b 1
)
exit /b 0

:RunFinal
call :CheckFlutter
if errorlevel 1 exit /b 1
echo --- BUILDING ^& RUNNING WINDOWS (RELEASE, FINAL-USER) ---
call :ResetIconFonts
call flutter run -d windows --release
if errorlevel 1 (
    echo Build or run failed.
    exit /b 1
)
exit /b 0

:Clean
call :CheckFlutter
if errorlevel 1 exit /b 1
echo --- CLEANING PROJECT ---
call flutter clean
if errorlevel 1 exit /b 1
call flutter pub get
if errorlevel 1 exit /b 1
echo Clean complete.
exit /b 0

:BuildRelease
call :CheckFlutter
if errorlevel 1 exit /b 1
echo --- BUILDING WINDOWS (RELEASE) ---
call :ResetIconFonts
call flutter build windows --release
if errorlevel 1 (
    echo Windows release build failed.
    exit /b 1
)
echo Build complete. Output at build\windows\x64\runner\Release\
exit /b 0

:: Always builds first, rather than packing whatever bundle an earlier
:: build left behind - the same rule run_task.sh follows for the Linux
:: packages. The bundle folder is emptied first too: Flutter only ever
:: adds to it, so a DLL from a plugin since removed would ship on.
:PackWindows
where cmake >nul 2>nul
if errorlevel 1 (
    echo Error: cmake not found in PATH.
    exit /b 1
)
if exist "build\windows\x64\runner\Release" rd /s /q "build\windows\x64\runner\Release"
call :BuildRelease
if errorlevel 1 exit /b 1

echo --- PACKING WINDOWS (ZIP ^& MSI WHEN AVAILABLE) ---
call :GetVersion
echo Version: %VERSION%

:: Drop this version's packs from an earlier run, so a pack made without
:: WiX does not leave an old MSI beside a new ZIP, looking current.
set "PACKAGE_BASE=MyTube_%VERSION%_windows_x64"
if exist "build\outputs\%PACKAGE_BASE%.zip" del /q "build\outputs\%PACKAGE_BASE%.zip"
if exist "build\outputs\%PACKAGE_BASE%.msi" del /q "build\outputs\%PACKAGE_BASE%.msi"

where wix >nul 2>nul
if errorlevel 1 (
    echo WiX Toolset not found. Packing the portable ZIP only.
)

echo Configuring packager...
if exist "build\windows\packaging" rd /s /q "build\windows\packaging"
cmake -S windows/deploy -B build/windows/packaging
if errorlevel 1 (
    echo Packaging configuration failed.
    exit /b 1
)

echo Packaging...
cmake --build build/windows/packaging --target package --config Release
if errorlevel 1 (
    echo Packaging failed.
    exit /b 1
)

if not exist "build\outputs" mkdir "build\outputs"

set "ZIP_SOURCE=build\windows\packaging\%PACKAGE_BASE%.zip"
set "MSI_SOURCE=build\windows\packaging\%PACKAGE_BASE%.msi"

if not exist "%ZIP_SOURCE%" (
    echo Error: expected ZIP not found: %ZIP_SOURCE%
    exit /b 1
)
move /y "%ZIP_SOURCE%" "build\outputs\" >nul
call :ReportArtifact "build\outputs\%PACKAGE_BASE%.zip"

if exist "%MSI_SOURCE%" (
    move /y "%MSI_SOURCE%" "build\outputs\" >nul
    call :ReportArtifact "build\outputs\%PACKAGE_BASE%.msi"
) else (
    echo MSI not produced. Install the WiX Toolset to get one.
)

echo Pack complete. Artifacts are in build\outputs\
exit /b 0

:ReportArtifact
set /a "SIZE_MB=%~z1 / 1048576"
echo Artifact: %~1 (!SIZE_MB! MB)
exit /b 0

:GetVersion
set "VERSION="
for /f "tokens=2 delims=: " %%a in ('findstr /b "version:" pubspec.yaml') do (
    if not defined VERSION set "VERSION=%%a"
)
:: Up to the first + or -, the same x.y.z windows\deploy\CMakeLists.txt
:: names the packages with (and that an MSI can hold).
for /f "tokens=1 delims=+-" %%a in ("%VERSION%") do set "VERSION=%%a"
exit /b 0

:: The asset step that tree-shakes icon fonts doesn't list app.dill as an
:: input, so a Dart-only change that starts using a new icon shipped a font
:: without its glyph and the icon drew blank. Dropping its stamp makes every
:: build subset the fonts again (reset_icon_font_subset in run_task.sh).
:ResetIconFonts
if exist ".dart_tool\flutter_build" for /d %%d in (".dart_tool\flutter_build\*") do if exist "%%d\release_bundle_windows-x64_assets.stamp" del /q "%%d\release_bundle_windows-x64_assets.stamp"
exit /b 0

:CheckFlutter
where flutter >nul 2>nul
if errorlevel 1 (
    echo Error: flutter not found in PATH.
    exit /b 1
)
exit /b 0
