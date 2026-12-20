## CPU-side backing for exact pixel deltas. Stride is independent of the
## visible extent, so resizing within capacity does not move the overlap.

import std/[bitops, options]
import ./[codec, protocol]

type
  PixelPlane* = object
    bytes*: seq[byte]
    width*, height*, stride*: int

  FrameAssembler* = object
    plane*: PixelPlane
    cfg*: ConfigureMsg
    seq*, lastSeq*: uint32
    active*, hasFrame*: bool
    overlapW, overlapH, missing: int
    coverage: seq[uint64]

const
  frameChunkBytes* = 256 * 1024
  frameChunkRects* = 256

proc setExtent*(plane: var PixelPlane; width, height: int) =
  if width > plane.stride or height > plane.bytes.len div max(4, plane.stride * 4):
    let stride = ((max(width, plane.stride) + 255) div 256) * 256
    let oldCapacity = plane.bytes.len div max(4, plane.stride * 4)
    let capacity = ((max(height, oldCapacity) + 255) div 256) * 256
    var next = newSeqUninit[byte](stride * capacity * 4)
    for y in 0 ..< min(plane.height, height):
      copyMem(addr next[y * stride * 4], addr plane.bytes[y * plane.stride * 4],
        min(plane.width, width) * 4)
    plane.stride = stride
    plane.bytes = move(next)
  plane.width = width
  plane.height = height

proc packed*(plane: PixelPlane): seq[byte] =
  let rowBytes = plane.width * 4
  result = newSeqUninit[byte](rowBytes * plane.height)
  for y in 0 ..< plane.height:
    copyMem(addr result[y * rowBytes], unsafeAddr plane.bytes[y * plane.stride * 4],
      rowBytes)

proc copyRect*(dst: var PixelPlane; src: PixelPlane; r: DeviceRect) =
  for y in int(r.y) ..< int(r.y + r.h):
    let di = (y * dst.stride + int(r.x)) * 4
    let si = (y * src.stride + int(r.x)) * 4
    copyMem(addr dst.bytes[di], unsafeAddr src.bytes[si], int(r.w) * 4)

proc intersect*(a, b: DeviceRect): Option[DeviceRect] =
  let x = max(a.x, b.x)
  let y = max(a.y, b.y)
  let right = min(a.x + a.w, b.x + b.w)
  let bottom = min(a.y + a.h, b.y + b.h)
  if x < right and y < bottom:
    result = some(DeviceRect(x: x, y: y, w: right - x, h: bottom - y))

proc subtract(rect, covered: DeviceRect; into: var seq[DeviceRect]) =
  let intersection = intersect(rect, covered)
  if intersection.isNone:
    into.add rect
    return
  let r = intersection.get
  let right = rect.x + rect.w
  let bottom = rect.y + rect.h
  if rect.y < r.y:
    into.add DeviceRect(x: rect.x, y: rect.y, w: rect.w, h: r.y - rect.y)
  if r.y + r.h < bottom:
    into.add DeviceRect(x: rect.x, y: r.y + r.h, w: rect.w, h: bottom - r.y - r.h)
  if rect.x < r.x:
    into.add DeviceRect(x: rect.x, y: r.y, w: r.x - rect.x, h: r.h)
  if r.x + r.w < right:
    into.add DeviceRect(x: r.x + r.w, y: r.y, w: right - r.x - r.w, h: r.h)

proc disjointRects*(rects: openArray[DeviceRect]; extent: DeviceRect): seq[DeviceRect] =
  for rect in rects:
    let clipped = intersect(rect, extent)
    if clipped.isNone: continue
    var remaining = @[clipped.get]
    for covered in result:
      var next: seq[DeviceRect]
      for r in remaining: subtract(r, covered, next)
      remaining = move(next)
      if remaining.len == 0: break
    result.add remaining

iterator changedRuns*(plane: var PixelPlane; rects: openArray[DeviceRect];
                      pixels: openArray[byte]; overlapW, overlapH: int):
                      tuple[rect: DeviceRect, offset: int] =
  ## Canonical runs contain only changed pixels. Whole unchanged rows use a
  ## bulk comparison, and newly exposed pixels always enter the transaction.
  var offset = 0
  for r in rects:
    let w = int(r.w)
    for y in int(r.y) ..< int(r.y + r.h):
      let x = int(r.x)
      let di = (y * plane.stride + x) * 4
      let known = if y < overlapH: clamp(overlapW - x, 0, w) else: 0
      let old = cast[ptr UncheckedArray[uint32]](addr plane.bytes[di])
      let row = cast[ptr UncheckedArray[uint32]](unsafeAddr pixels[offset])
      if known < w or not equalMem(old, row, w * 4):
        var i = 0
        while i < w:
          while i < known and old[i] == row[i]: inc i
          if i == w: break
          let first = i
          while i < known and old[i] != row[i]: inc i
          if i == known: i = w
          let start = offset + first * 4
          copyMem(addr plane.bytes[di + first * 4], unsafeAddr pixels[start], (i - first) * 4)
          yield (DeviceRect(x: uint32(x + first), y: uint32(y), w: uint32(i - first), h: 1), start)
      offset += w * 4

proc start*(f: var FrameAssembler; seq: uint32; cfg: ConfigureMsg) =
  let w = uint64(cfg.canvasW)
  let h = uint64(cfg.canvasH)
  if f.active or (f.hasFrame and cast[int32](seq - f.lastSeq) <= 0) or
      (not cfg.full and (not f.hasFrame or cfg.baseline != f.lastSeq)) or
      not (w in 1'u64 .. 16384'u64 and h in 1'u64 .. 16384'u64 and
           w * h <= uint64(maxPayload div 2)) or
      not (cfg.logicalW > 0 and cfg.logicalH > 0 and cfg.pixelScale > 0 and
           cfg.logicalW < Inf and cfg.logicalH < Inf and cfg.pixelScale < Inf):
    raise newException(StreamError, "invalid stream frame start")
  f.overlapW = if cfg.full: 0 else: min(int(w), f.plane.width)
  f.overlapH = if cfg.full: 0 else: min(int(h), f.plane.height)
  f.plane.setExtent(int(w), int(h))
  f.missing = int(w * h) - f.overlapW * f.overlapH
  f.coverage.setLen((f.missing + 63) div 64)
  if f.coverage.len > 0:
    zeroMem(addr f.coverage[0], f.coverage.len * sizeof(uint64))
  f.cfg = cfg
  f.seq = seq
  f.active = true

proc cover(f: var FrameAssembler; first, length: int) =
  var i = first
  let stop = first + length
  while i < stop:
    let bit = i mod 64
    let run = min(stop - i, 64 - bit)
    let mask = (high(uint64) shr (64 - run)) shl bit
    let word = i div 64
    f.missing -= countSetBits(mask and not f.coverage[word])
    f.coverage[word] = f.coverage[word] or mask
    i += run

proc apply*(f: var FrameAssembler; frame: FrameMsg): int =
  if not f.active or frame.seq != f.seq or frame.rects.len > frameChunkRects:
    raise newException(StreamError, "unexpected stream frame chunk")
  let w = f.plane.width
  let h = f.plane.height
  for r in frame.rects:
    if r.w == 0 or r.h == 0 or uint64(r.x) + uint64(r.w) > uint64(w) or
        uint64(r.y) + uint64(r.h) > uint64(h):
      raise newException(StreamError, "stream rectangle outside frame")
    result += int(r.w) * int(r.h) * 4
    if result > frameChunkBytes:
      raise newException(StreamError, "stream frame chunk too large")
  let pixels = decodePixels(frame.codec, frame.pixels, result)
  var offset = 0
  for r in frame.rects:
    let x = int(r.x)
    let right = x + int(r.w)
    let rowBytes = int(r.w) * 4
    for y in int(r.y) ..< int(r.y + r.h):
      copyMem(addr f.plane.bytes[(y * f.plane.stride + x) * 4],
        unsafeAddr pixels[offset], rowBytes)
      if f.missing > 0:
        if y >= f.overlapH:
          f.cover(y * w - f.overlapH * f.overlapW + x, int(r.w))
        elif right > f.overlapW:
          let left = max(x, f.overlapW)
          f.cover(y * (w - f.overlapW) + left - f.overlapW, right - left)
      offset += rowBytes

proc commit*(f: var FrameAssembler; seq: uint32) =
  if not f.active or f.seq != seq or f.missing != 0:
    raise newException(StreamError, "incomplete stream frame")
  f.active = false
  f.hasFrame = true
  f.lastSeq = seq
