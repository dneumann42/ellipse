import std/math

import bumpy, vmath
export bumpy, vmath

type
  ScalingMode* = enum
    FillCrop, Fit, Stretch, IntegerFit, IntegerCover, NativePixels
  ScalingTransform* = object
    viewport*: bumpy.Rect
    scale*, offset*: Vec2

func scalingTransform*(logical, drawable: Vec2; mode = Fit): ScalingTransform =
  if not (logical.x > 0 and logical.x < Inf and logical.y > 0 and logical.y < Inf and
      drawable.x > 0 and drawable.x < Inf and drawable.y > 0 and drawable.y < Inf):
    raise newException(ValueError, "Scaling dimensions must be positive")
  let ratio = drawable / logical
  let fitted = min(ratio.x, ratio.y)
  let uniform = case mode
    of FillCrop: max(ratio.x, ratio.y)
    of Fit, Stretch: fitted
    of IntegerFit: (if fitted >= 1: floor(fitted) else: fitted)
    of IntegerCover: max(1.0'f32, ceil(max(ratio.x, ratio.y)))
    of NativePixels: 1'f32
  result.scale = if mode == Stretch: ratio else: vec2(uniform)
  let scaledSize = logical * result.scale
  result.offset = (drawable - scaledSize) * 0.5'f32
  result.viewport = rect(max(result.offset, 0'f32), min(scaledSize, drawable))

func toDrawable*(t: ScalingTransform; point: Vec2): Vec2 =
  point * t.scale + t.offset

func toLogical*(t: ScalingTransform; point: Vec2): Vec2 =
  (point - t.offset) / t.scale

func windowToLogical*(t: ScalingTransform; point, windowSize, drawableSize: Vec2): Vec2 =
  if not (windowSize.x > 0 and windowSize.y > 0):
    raise newException(ValueError, "Window dimensions must be positive")
  t.toLogical(point * drawableSize / windowSize)

func letterboxRect*(logicalW: float32; logicalH: float32;
                    windowW: float32; windowH: float32): Rect =
  if logicalW <= 0 or logicalH <= 0 or windowW <= 0 or windowH <= 0:
    result = rect(0'f32, 0'f32, 0'f32, 0'f32)
    return
  let fit = min(windowW / logicalW, windowH / logicalH)
  let whole = floor(fit)
  let scale = if whole >= 1: whole else: fit
  result = rect((windowW - logicalW * scale) / 2,
                (windowH - logicalH * scale) / 2,
                logicalW * scale, logicalH * scale)

func cappedLetterboxRect*(logicalW: float32; logicalH: float32;
                          maxScale: float32;
                          windowW: float32; windowH: float32): Rect =
  result = letterboxRect(logicalW, logicalH, windowW, windowH)
  if maxScale >= 1 and result.w > logicalW * maxScale:
    let w = logicalW * maxScale
    let h = logicalH * maxScale
    result = rect((windowW - w) / 2, (windowH - h) / 2, w, h)

func fillLetterboxRect*(logicalW: float32; logicalH: float32;
                        windowW: float32; windowH: float32): Rect =
  if logicalW <= 0 or logicalH <= 0 or windowW <= 0 or windowH <= 0:
    result = rect(0'f32, 0'f32, 0'f32, 0'f32)
    return
  let t = scalingTransform(vec2(logicalW, logicalH),
                           vec2(windowW, windowH), IntegerCover)
  result = rect(t.offset, vec2(logicalW, logicalH) * t.scale)

func displayScale*(letterbox: Rect; logicalW: float32): float32 =
  result = if logicalW > 0: letterbox.w / logicalW else: 1.0'f32

func snapDevice*(point: Vec2; scale: float32): Vec2 =
  if scale <= 0:
    result = point
    return
  result = vec2(round(point.x * scale) / scale,
                round(point.y * scale) / scale)
