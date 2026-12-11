import bumpy, vmath
export bumpy, vmath

type
  ScalingMode* = enum
    FillCrop, Fit, Stretch, IntegerFit, NativePixels
  ScalingTransform* = object
    viewport*: bumpy.Rect
    scale*, offset*: Vec2

func scalingTransform*(logical, drawable: Vec2; mode = Fit): ScalingTransform =
  ## `Fit` letterboxes by default: the whole logical frame stays visible,
  ## centred in the drawable, with bars where the aspects differ.
  if not (logical.x > 0 and logical.x < Inf and logical.y > 0 and logical.y < Inf and
      drawable.x > 0 and drawable.x < Inf and drawable.y > 0 and drawable.y < Inf):
    raise newException(ValueError, "Scaling dimensions must be positive")
  let ratio = drawable / logical
  let fitted = min(ratio.x, ratio.y)
  let uniform = case mode
    of FillCrop: max(ratio.x, ratio.y)
    of Fit, Stretch: fitted
    of IntegerFit: (if fitted >= 1: floor(fitted) else: fitted)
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
