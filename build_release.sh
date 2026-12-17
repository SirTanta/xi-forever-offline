#!/usr/bin/env bash
# Builds "XI-Forever-Offline" in this folder: the Linux launcher with Python inside, so players need no Python.
# The Linux twin of build_release.ps1 (same contents: the kit's scripts stay .py files next to it and run through it,
# "XI-Forever-Offline --run script.py"). Used by the GitHub workflow .github/workflows/linux-release.yml; it also works
# on any Linux PC with Python 3.10+, Tk and the MariaDB client library (Ubuntu/Debian: python3-tk libmariadb-dev).
#   ./build_release.sh            build
#   PYTHON=python3.12 ./build_release.sh
set -euo pipefail
cd "$(dirname "$0")"
PYTHON="${PYTHON:-python3}"

extra=()
if [ "$(uname -s)" = Darwin ]; then
  test "$(uname -m)" = arm64
  export PATH="$(brew --prefix mariadb)/bin:$PATH"
  extra=(psutil)
fi

# A private Python for the build (build/venv), so the system's Python is never touched.
if [ ! -x build/venv/bin/python ]; then
  "$PYTHON" -m venv build/venv
fi
py=build/venv/bin/python
"$py" -m pip install --disable-pip-version-check pyinstaller "mariadb<2" bcrypt pillow certifi "${extra[@]}"

# The kit's scripts run inside the launcher but are not part of it, so PyInstaller cannot see what they import:
# bundle the whole standard library (minus its tests and tools), the database driver and the launcher's modules.
skip="idlelib test lib2to3 ensurepip turtledemo turtle pydoc_data venv distutils msilib winreg winsound msvcrt nt _winapi nis spwd ossaudiodev"
# (2026-12-15) with every submodule of a package (html.parser for World Monitor 2.76): build_stdlist.py
# macOS ships Bash 3, which has no mapfile.
"$py" build_stdlist.py "$skip" > build/stdlib.txt
std=()
while IFS= read -r module; do std+=("$module"); done < build/stdlib.txt
hidden=("${std[@]}" "${extra[@]}" bcrypt certifi mariadb PIL.Image PIL.ImageTk PIL._tkinter_finder
        PIL.ImageDraw PIL.ImageFont PIL.ImageFilter PIL.ImageChops PIL.ImageStat   # forever_beta_shirt.py
        launcher_core launcher_squad launcher_rules launcher_icons launcher_personality
        launcher_thirdparty launcher_setup launcher_game launcher_gamefiles launcher_client launcher_update launcher_linux
        launcher_passport launcher_coop launcher_coop_gui launcher_contrib
        launcher_pages launcher_widgets launcher_settings launcher_gamepad launcher_theme launcher_hood launcher_dlss5 launcher_dlss5_linux launcher_mods launcher_crystalboy_sync server_spells launcher_hd launcher_hd_gui launcher_stinkshell launcher_hardcore launcher_hardcore_gui launcher_armory launcher_armory_gui launcher_ventures launcher_vanasync launcher_charcards launcher_charcards_gui launcher_gm_graphics launcher_puppet launcher_puppet_gui launcher_recruit_merits launcher_recruit_merits_gui launcher_app_gear launcher_trove)
if [ "$(uname -s)" = Darwin ]; then
  hidden+=(launcher_macos)
fi
opts=(--noconfirm --onefile --name XI-Forever-Offline
      --distpath "$PWD" --workpath "$PWD/build/pyinstaller" --specpath "$PWD/build/pyinstaller"
      --collect-all mariadb --collect-data certifi)
for m in "${hidden[@]}"; do opts+=(--hidden-import "$m"); done

"$py" -m PyInstaller "${opts[@]}" launcher_gui.pyw

echo
echo "Built: $PWD/XI-Forever-Offline"
echo "Quick check (runs the personality tests through it):"
chmod +x XI-Forever-Offline
./XI-Forever-Offline --run "$PWD/dev/personality-tests/test_personality.py"
# (2026-11-25) Ventures: launcher_ventures added to the module list above
