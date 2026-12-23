#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
out="$root/bin"
work="$out/.wayland-runtime"
prefix="$work/install"
mkdir -p "$work"

build() {
    project=$1 version=$2
    shift 2
    source="$work/$project-$version"
    archive="$work/$project-$version.tar.gz"
    if [ ! -f "$source/CMakeLists.txt" ]; then
        curl --fail --location --silent --show-error --retry 2 \
            "https://codeload.github.com/libsdl-org/$project/tar.gz/refs/tags/release-$version" \
            -o "$archive"
        tar -xzf "$archive" -C "$work"
        mv "$work/$project-release-$version" "$source"
    fi
    if [ "$project" = SDL ]; then
        # Downstream patch: allow transparent GPU windows on Vulkan.
        # Applied once per extracted source tree (marker file); to
        # rebuild without it, remove the marker + patch block below
        # and delete $source. See docs/transparent-windows.md.
        patch_marker="$source/.ellipse-gpu-transparent-claim.patch"
        if [ ! -f "$patch_marker" ]; then
            patch -p1 -d "$source" < "$root/tools/patches/sdl-3.4.20-gpu-transparent-claim.patch"
            touch "$patch_marker"
        fi
    fi
    cmake -S "$source" -B "$work/$project-build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
        -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_PREFIX_PATH="$prefix" \
        -DCMAKE_INSTALL_RPATH='$ORIGIN' -DBUILD_SHARED_LIBS=ON "$@"
    cmake --build "$work/$project-build"
    cmake --install "$work/$project-build"
    cp "$source/LICENSE.txt" "$out/$project-LICENSE.txt"
}

build SDL 3.4.20 \
    -DSDL_X11=OFF -DSDL_WAYLAND=ON -DSDL_WAYLAND_SHARED=OFF \
    -DSDL_KMSDRM=OFF -DSDL_OPENGL=OFF -DSDL_DUMMYVIDEO=OFF -DSDL_OFFSCREEN=ON \
    -DSDL_STATIC=OFF -DSDL_SHARED=ON -DSDL_TEST_LIBRARY=OFF
build SDL_image 3.4.8 -DSDLIMAGE_VENDORED=OFF -DSDLIMAGE_SAMPLES=OFF -DSDLIMAGE_TESTS=OFF
build SDL_ttf 3.2.2 -DSDLTTF_VENDORED=OFF -DSDLTTF_SAMPLES=OFF -DSDLTTF_STRICT=ON -DSDLTTF_PLUTOSVG=OFF

# Keep the unversioned names expected by the bindings and the SONAME links.
cp -P "$prefix"/lib/libSDL3*.so* "$out/"
: > "$out/.ellipse-wayland-runtime"
