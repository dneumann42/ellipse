#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
if [ ! -f third_party/sdl3-mingw/bin/SDL3.dll ]; then
  sh tools/windows/get-sdl3.sh
fi
mkdir -p bin/windows-tests
cp third_party/sdl3-mingw/bin/*.dll bin/windows-tests/
for t in testLayouts testTooltip; do
  echo "=== build $t ==="
  nim c --os:windows --cpu:amd64 --nimcache:nimcache-win -o:bin/windows-tests/$t.exe tests/$t.nim
done
export WINEPREFIX="${WINEPREFIX:-$HOME/.wine-ellipse-win}"
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree=,mshtml=}"
export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-offscreen}"
for t in testLayouts testTooltip; do
  echo "=== run $t (wine) ==="
  timeout 600 wine bin/windows-tests/$t.exe
done
echo "windows smoke OK"
