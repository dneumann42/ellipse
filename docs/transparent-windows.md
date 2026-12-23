# Transparent windows: SDL GPU claim block, vendored patch, proper fix

Status: RESOLVED via vendored SDL patch (2026-12-23, alatar-bar
work). Transparent layer surfaces now claim normally and present
through the GPU swapchain like every other ellipse window. The
wl_shm present path built as a workaround is removed from
applications/guiPlugin (presentArgb remains in overlays/waylandShm
as a generic API with the dst-clear fix).

## Symptom (original)

A layer surface (or any window) created with transparency through the
normal ellipse path died at startup:

    Claim 2D window: The GPU API doesn't support transparent windows

## Root cause (verified in bundled SDL 3.4.20 source)

tools/build-wayland-runtime.sh builds SDL 3.4.20 into
bin/.wayland-runtime. In that source tree:

- src/gpu/SDL_gpu.c:3245 — SDL_ClaimWindowForGPUDevice unconditionally
  rejects any window with SDL_WINDOW_TRANSPARENT set, on every backend.
- src/gpu/vulkan/SDL_gpu_vulkan.c:4750 — the Vulkan backend itself is
  ready: with the transparent flag set it selects
  VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR when supported.

The old ellipse bar never hit this because it rendered via
SDL_Renderer (platform/display.nim: WINDOW_TRANSPARENT +
SDL_CreateRenderer), an API with no such gate. Artist2D is SDL_GPU-only.

## Vendored patch (the fix)

tools/patches/sdl-3.4.20-gpu-transparent-claim.patch, applied by
tools/build-wayland-runtime.sh after extracting the SDL tarball
(marker: .ellipse-gpu-transparent-claim.patch in the source tree).
The patch conditions the claim check on the requesting window and
driver: transparent windows are rejected only when the GPU driver
is not Vulkan (SDL_GetGPUDeviceDriver check); Vulkan proceeds to
its existing alpha-swapchain path. Non-Vulkan drivers keep the
upstream error, and opaque windows are untouched.

Rebuild: nimble waylandRuntime (in this checkout). To rebuild
without the patch: delete the patch block in the build script,
the patch file, and the extracted SDL source dir
(bin/.wayland-runtime/SDL-3.4.20*), then rerun. To force a clean
re-patch of an existing tree: remove the marker file and the
patched hunk reverts are NOT automatic — delete the source dir.

Consumers outside ellipse/bin (e.g. alatar-bar) ship the runtime
libs beside the binary (cp -P bin/libSDL3*.so* <app>/bin/) and carry
an $ORIGIN rpath; the nim sdl3 bindings dlopen libSDL3.so.0, which
then resolves to the patched copy. System SDL (/usr/lib, any
version) is NOT patched and will still reject transparent claims.

## Ellipse-side changes that came with it

- applications.nim tryLayerWindow sets
  SDL_PROP_WINDOW_CREATE_TRANSPARENT_BOOLEAN from
  LayerConfig.transparent again (the wl_shm workaround had forced
  false); createApplication always claims the window for layered
  surfaces.
- drawing/artist2d/drawing.nim presentPixelCanvas: when
  background.a < 1 the window pass now clears to transparent black
  (some(transparent2D)) instead of leaving swapchain alpha
  undefined, so undrawn pixels present alpha 0 on transparent
  windows (and defined black on opaque ones).
- overlays/waylandShm.presentArgb + dst clear-before-blend fix
  remain (generic API; the blend-without-clear ghosting bug found
  live is fixed there for any future shm alpha present).

## Previous workaround (removed)

Transparent layer surfaces skipped the SDL transparency flag and
GPU claim; guiPlugin painted guiCanvas and presented it through
wl_shm ARGB8888 in afterPresent (readPixels + SDL surface blit).
Removed when the patch landed. Its postmortem (blend without
dst clear accumulating ghosts; occurrence-keyed widget IDs in app
code corrupting partial replays during startup churn) is in the
alatar_bar history; the dst-clear fix above is the durable part.
