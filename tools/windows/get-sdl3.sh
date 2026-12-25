#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
dest="$root/third_party/sdl3-mingw/bin"
mkdir -p "$dest"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fetch() {
  curl -fsSL -o "$tmp/pkg.tar.gz" "$1"
  tar xzf "$tmp/pkg.tar.gz" -C "$tmp"
}
fetch "https://github.com/libsdl-org/SDL/releases/download/release-3.4.22/SDL3-devel-3.4.22-mingw.tar.gz"
cp "$tmp"/SDL3-3.4.22/x86_64-w64-mingw32/bin/*.dll "$dest"/
fetch "https://github.com/libsdl-org/SDL_ttf/releases/download/release-3.2.2/SDL3_ttf-devel-3.2.2-mingw.tar.gz"
cp "$tmp"/SDL3_ttf-3.2.2/x86_64-w64-mingw32/bin/*.dll "$dest"/
fetch "https://github.com/libsdl-org/SDL_image/releases/download/release-3.4.10/SDL3_image-devel-3.4.10-mingw.tar.gz"
cp "$tmp"/SDL3_image-3.4.10/x86_64-w64-mingw32/bin/*.dll "$dest"/
curl -fsSL -o "$tmp/zstd.zip" "https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-v1.5.7-win64.zip"
python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$tmp/zstd.zip" "$tmp/zstd"
cp "$tmp"/zstd/zstd-v1.5.7-win64/dll/libzstd.dll "$dest"/
echo "Windows runtime dlls in $dest:"
ls "$dest"
