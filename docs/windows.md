# Windows builds

Ellipse cross-compiles to Windows from Linux with zig's bundled
mingw-w64 target; the resulting binaries run under Wine for testing
and natively on Windows unchanged.

## Setup

```sh
sh tools/windows/get-sdl3.sh   # SDL3/SDL_ttf/SDL_image/zstd dlls → third_party/sdl3-mingw/bin/
```

Requires `zig` and `wine` on PATH. `config.nims` switches the C
compiler/linker to `tools/windows/zigcc.sh`
(`zig cc -target x86_64-windows-gnu`) whenever the target is Windows.
Native Windows builds override with
`--gcc.exe:gcc --gcc.linkerexe:gcc` (MSYS2 mingw).

## Smoke test

```sh
nimble windowsSmoke
```

Cross-compiles `testLayouts` and `testTooltip` and runs them under
Wine (`SDL_VIDEODRIVER=offscreen`). Downstream apps (e.g. Koral,
`packaging/windows/`) use the same toolchain for their full suites.

## Compiled away on Windows

`when defined(windows)` stubs; Linux behaviour unchanged:

- `platform/layershellStub` — no layer-shell attach; plain windows
- `overlays/nativeStub` — no native external overlay windows
  (monitor enumeration via SDL/Win32 still works)
- `platform/fdwatchStub` — no poll-based fd watching
- `streaming/serverPluginStub` — no headless streaming server

Applications using the stubbed pieces degrade to their existing
fallbacks (plain window, in-app panes).
