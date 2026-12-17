# Builds "XI Forever Offline.exe" in this folder: the launcher with Python inside, so players need no Python.
# The kit's scripts (the AH and conquest simulators, squad chat, the bot chat helper, the tools) stay as .py files next
# to it and run through the exe ("XI Forever Offline.exe --run script.py"). Your own launcher_gui.pyw keeps working.
# Run in PowerShell:  cd C:\FFXISOLO ; Set-ExecutionPolicy -Scope Process Bypass ; .\build_release.ps1
# It builds in its own Python environment (build\venv), so it never changes the Python your launcher uses.
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

# A private Python for the build (build\venv), so your own Python and the running launcher are never touched.
$venv = Join-Path $PSScriptRoot "build\venv"
if (-not (Test-Path (Join-Path $venv "Scripts\python.exe"))) {
  python -m venv $venv
  if ($LASTEXITCODE -ne 0) { throw "Could not make the build environment (python -m venv)" }
}
$py = Join-Path $venv "Scripts\python.exe"
# Pinned to the versions the last release was built with (datadecay, 2026-11-18: a new upload of any of these can't
# change a build without us choosing to). Raise a pin on purpose, test, then release.
# (2026-12-09) pywebview .. typing_extensions: VanaSync 0.11.0's themed window (vanasync/shell_host.py, Edge WebView2)
& $py -m pip install --disable-pip-version-check `
    "pyinstaller==6.22.3" "pyinstaller-hooks-contrib==2026.10" "altgraph==0.17.5" "pefile==2024.8.26" `
    "pywin32-ctypes==0.2.3" "packaging==26.3" "setuptools==84.2.1" `
    "mariadb==1.1.15" "bcrypt==5.0.0" "pillow==13.0.0" "certifi==2026.10.23" `
    "pywebview==6.2.1" "pythonnet==3.2.1" "clr_loader==0.3.1" "cffi==2.1.1" "pycparser==3.12" `
    "bottle==0.13.5" "proxy_tools==0.1.0" "typing_extensions==4.16.0"
if ($LASTEXITCODE -ne 0) { throw "pip install failed" }

# The kit's scripts run inside the exe but are not part of it, so PyInstaller cannot see what they import:
# bundle the whole standard library (minus its tests and tools), the database drivers and the launcher's modules.
$skip = "idlelib test lib2to3 ensurepip turtledemo turtle pydoc_data venv distutils msilib"
# (2026-12-15) with every submodule of a package (html.parser for World Monitor 2.76): build_stdlist.py
$std = & $py (Join-Path $PSScriptRoot "build_stdlist.py") $skip
$hidden = @($std -split "`r?`n" | Where-Object { $_ }) + @("bcrypt", "certifi", "mariadb", "PIL.Image", "PIL.ImageTk",
            "PIL.ImageDraw", "PIL.ImageFont", "PIL.ImageFilter", "PIL.ImageChops", "PIL.ImageStat",   # forever_beta_shirt.py
            "launcher_core", "launcher_squad", "launcher_rules", "launcher_icons", "launcher_personality",
            "launcher_thirdparty", "launcher_setup", "launcher_game", "launcher_gamefiles", "launcher_client",
            "launcher_passport", "launcher_coop", "launcher_coop_gui", "launcher_contrib",
            "launcher_pages", "launcher_widgets", "launcher_settings", "launcher_gamepad", "launcher_theme", "launcher_hood",
            "launcher_hd", "launcher_hd_gui", "launcher_stinkshell", "launcher_hardcore", "launcher_hardcore_gui", "launcher_linux", "launcher_armory", "launcher_armory_gui", "launcher_ventures" <# (2026-11-25) Ventures #>, "launcher_vanasync" <# (2026-11-25) VanaSync #>, "launcher_charcards", "launcher_charcards_gui" <# (2026-11-25) character cards #>, "launcher_squad_backup", "launcher_puppet", "launcher_puppet_gui", "launcher_recruit_merits", "launcher_recruit_merits_gui", "launcher_app_gear" <# (2026-12-15) gear changes from the app #> <# (2026-12-03) the Squad tab's Automaton page #>, "launcher_era_shift" <# (2026-11-28) era NPC numbers #>, "launcher_mariadb_fallback" <# (2026-12-02) MariaDB 10.11 when 11.4 freezes #>, "launcher_era_paths" <# (2026-12-03) era files where the game reads them #>, "launcher_second_window" <# (2026-12-03) the dualbox window's size on the Graphics page #>, "launcher_era_pack" <# (2026-12-03) the era files follow the game version #>, "launcher_gamecheck" <# (2026-12-03) the Check game files button #>, "launcher_presets" <# (2026-12-04) Era+, Era Classic, Easy mode #>, "launcher_devdb" <# (2026-11-30) a dev install's database at PLAY #>, "launcher_gm_graphics" <# (2026-11-30) the GM game's own window settings #>, "launcher_trove", "launcher_world_monitor" <# (2026-12-04) kenny-wong's World monitor #>, "launcher_market" <# (2026-12-09) the app's Auction House #>, "launcher_dlss5", "launcher_dlss5_linux", "launcher_mods" <# (2026-12-14) the Mods page #>, "launcher_crystalboy_sync" <# (2026-12-14) Crystal Boy saves with the app #>, "server_spells" <# (2026-12-10) the DLSS 5 page #>, "launcher_crystal", "launcher_crystal_options" <# (2026-12-12) the crystal WORLD, RULES and OPTIONS pages #>, "launcher_crystal_squad", "launcher_crystal_system" <# (2026-12-15) the crystal SQUADS and SYSTEM pages #>, "launcher_dialogs" <# (2026-12-15) pop-ups in the launcher's look #>)
$opts = @("--noconfirm", "--onefile", "--windowed", "--name", "XI Forever Offline",
          "--icon", (Join-Path $PSScriptRoot "assets\ui\icon.ico"),
          "--distpath", $PSScriptRoot, "--workpath", (Join-Path $PSScriptRoot "build\pyinstaller"),
          "--specpath", (Join-Path $PSScriptRoot "build\pyinstaller"), "--collect-all", "mariadb", "--collect-data", "certifi",
          "--collect-all", "webview", "--collect-all", "pythonnet", "--collect-all", "clr_loader")
foreach ($m in $hidden) { $opts += @("--hidden-import", $m) }
# (2026-12-01) publisher, product and version in the exe's Properties > Details (antivirus programs trust anonymous exes less)
. (Join-Path $PSScriptRoot "build_versioninfo.ps1")
$verFile = Join-Path $PSScriptRoot "build\pyinstaller\version_info.txt"
$ver = New-XifoVersionFile -Path $verFile -Description "XI: Forever Offline launcher" -FileName "XI Forever Offline"
$opts += @("--version-file", $verFile)
Write-Host "Version info: $ver" -ForegroundColor DarkGray

& $py -m PyInstaller @opts (Join-Path $PSScriptRoot "launcher_gui.pyw")
if ($LASTEXITCODE -ne 0) { throw "PyInstaller failed" }

$exe = Join-Path $PSScriptRoot "XI Forever Offline.exe"
Write-Host "`nBuilt: $exe" -ForegroundColor Green
Write-Host "Quick check (runs the personality tests through the exe):" -ForegroundColor DarkGray
& $exe --run (Join-Path $PSScriptRoot "dev\personality-tests\test_personality.py") | Out-Host
