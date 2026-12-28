# Ellipse workspace dependencies (pinned)

Everything needed to rebuild this workspace on a fresh Linux desktop.
Versions below are the pins ellipse **v0.2.0** is tested against; every
dependent app (`alatar_bar`, `gothivania`, `Koral`, `ellwm`, `duck`,
`monitors`, `anima`, `banana`, `pazuzu`, `smoke`, `scratch`, `todos`)
pins the same ellipse/plugnim tags in its `.nimble` file.

## Pinned source dependencies

| Dependency | Source | Pin | Wiring |
|---|---|---|---|
| ellipse | https://github.com/dneumann42/ellipse | `v0.2.0` (this repo) | sibling checkout `../ellipse` |
| plugnim | https://github.com/dneumann42/plugnim | `v0.2.0` | sibling `../plugnim`; also `requires "https://github.com/dneumann42/plugnim#v0.2.0"` in `ellipse.nimble` |
| nifkit | https://github.com/dneumann42/nifkit (fork of puffball1567/nifkit) | branch `ellipse-pinned` @ `415e5bd429f25b0510782f9245bd9c89168efd28` | sibling `../nifkit`; also pinned `requires` in `ellipse.nimble` |
| niftree | vendored copy in `third_party/niftree/` | as vendored at ellipse v0.2.0 | no standalone published repo yet; `config.nims` prefers sibling `../niftree/src` when present, else the vendored copy |

Why the nifkit fork: ellipse uses the typed `DataNode` API and
anonymous-case serializer support from nifkit 0.5-in-development
(two local commits on upstream base `70a759a`: anonymous-case sum
types + serializer perf). Those commits are pushed to the fork
branch `ellipse-pinned` so any machine can fetch them. Upstream
puffball1567/nifkit has since published v0.5.0-v0.5.2 tags, but
ellipse v0.2.0 is pinned to the exact tested commit, not the tag.

Registry dependencies (installed by nimble from the requires in
`ellipse.nimble`, with their own transitive deps):

- `nim >= 2.4.4` (compiler; exact tested version 2.4.4)
- `sdl3 >= 1.1`, `vmath >= 3.0.0`, `chroma >= 1.0.0`,
  `bumpy >= 1.1.3`, `kiwiberry >= 0.6.1`

In a workspace clone, `config.nims` files add sibling paths *after*
`nimble.paths`, so siblings win over `~/.nimble/pkgs2` copies (stale
pkgs2 copies break incremental builds). A plain
`nimble install` consumer instead gets plugnim/nifkit from the
pinned requires above. Sibling checkouts must be at the pins in
this table.

## System packages

Build-time (Debian/Ubuntu names, as used by
`.github/workflows/release.yml`):

```sh
sudo apt-get install cmake ninja-build pkg-config libwayland-dev \
  wayland-protocols libxkbcommon-dev libegl-dev libgles-dev \
  libdecor-0-dev libdbus-1-dev libudev-dev libvulkan-dev \
  libfreetype-dev libharfbuzz-dev libpng-dev libjpeg-dev \
  libtiff-dev libwebp-dev libavif-dev
```

Arch equivalents:

```sh
sudo pacman -S --needed base-devel git cmake ninja pkgconf \
  wayland wayland-protocols libxkbcommon mesa vulkan-headers \
  libdecor dbus systemd \
  freetype2 harfbuzz libpng libjpeg-turbo libtiff libwebp libavif sdl3
```

Plus: `gcc`/`clang`, `curl`, `patch`, `tar`, `python3` (protocol
codegen tasks). Nim itself via choosenim: `choosenim 2.4.4`
(nimble ships with it).

The Linux SDL runtime is built from source (patched SDL 3.4.20 +
SDL_image/ttf) by `tools/build-wayland-runtime.sh` (`nimble
waylandRuntime`); it needs network access on first build and then
lives in `bin/`. No system SDL is used at runtime.

Optional tools, only for specific tasks/apps:

| Tool | Needed for |
|---|---|
| zig | Windows cross-builds (`tools/windows/`, Koral `windowsBuild`) |
| glslangValidator + spirv-val | smoke shader tasks |
| ffmpeg | Koral frame encoder (`nimble encoder`) |
| river / sway | running ellwm / alatar_bar (runtime compositors, not build deps) |
| gh | authoring tags/releases only |

## Fresh-machine setup

Layout: all checkouts side by side in one directory
(`~/Workspace2/` here). From a clone of this repo at the wanted tag:

```sh
git clone https://github.com/dneumann42/ellipse.git ~/Workspace2/ellipse
cd ~/Workspace2/ellipse && git checkout v0.2.0
sh tools/bootstrap-workspace.sh   # clones plugnim+nifkit pins, nimble install
nimble waylandRuntime             # patched SDL runtime (first build only)
nimble galleryTest                # headless check
```

Then copy/clone each app beside ellipse (they all use
`../ellipse`) and build with `nimble run` / its test task. Sibling
pins each app expects are spelled out in its `.nimble` header
comment and are identical to the table above.

> Warning: several app repos are local-only git (no GitHub remote
> yet: alatar_bar, Koral, duck, smoke) or not git repos at all
> (anima, banana, pazuzu, scratch, todos, ellwm). Copy those
> directories (or push private remotes) before relying on a new
> machine; the bootstrap script lists them. gothivania has a
> private GitHub repo (dneumann42/gothivania).