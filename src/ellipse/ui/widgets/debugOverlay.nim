import std/[math, strformat]
import chroma
import ./context

const FlashLife* = 700_000_000'i64

func reasonColor*(reason: DirtyReason): chroma.Color =
  case reason
  of NewRegion: color(0.35, 1, 0.45)
  of ParentRan: color(0.65, 0.65, 0.7)
  of DepsChanged: color(1, 0.85, 0.2)
  of TimerTick: color(0.3, 0.7, 1)
  of InputEvent: color(1, 0.55, 0.15)
  of Invalidated: color(0.85, 0.4, 1)
  of Resized: color(1, 1, 1)
  of Settled: color(0.4, 1, 1)
  of Descendant: color(0.75, 0.75, 0.8)

func reasonLabel(reason: DirtyReason): string =
  case reason
  of NewRegion: "new"
  of ParentRan: "parent"
  of DepsChanged: "deps"
  of TimerTick: "tick"
  of InputEvent: "input"
  of Invalidated: "invalidate"
  of Resized: "resize"
  of Settled: "settle"
  of Descendant: "path"

proc debugOverlayWake*(ui: WidgetUi; now: int64): Option[int64] =
  template rt: untyped = ui.gui.runtime
  if rt.debugOverlayPending:
    return some(max(now, rt.debugOverlayRetryAt))
  if not ui.gui.debug: return none(int64)
  var deadline = high(int64)
  if rt.records.len > 0:
    let expiry = rt.records[^1].at + FlashLife
    if expiry > rt.debugPaintAt: deadline = min(deadline, expiry)
  let present = rt.lastUiPresent()
  if present.isSome:
    let expiry = present.get + FpsWindow
    if expiry > rt.debugPaintAt: deadline = min(deadline, expiry)
    if rt.uiFps(now) != rt.debugPaintFps:
      deadline = min(deadline, rt.debugPaintAt + 250_000_000)
  if deadline != high(int64): some(deadline) else: none(int64)

proc debugOverlayDue*(ui: WidgetUi; now: int64): bool =
  let wake = ui.debugOverlayWake(now)
  wake.isSome and wake.get <= now

proc retryDebugOverlay*(ui: var WidgetUi; now: int64) =
  ui.gui.runtime.debugOverlayPending = true
  ui.gui.runtime.debugOverlayRetryAt = now + DefaultPeriod

proc drawDebugOverlay*(ui: var WidgetUi; artist: Artist2D; viewport: bumpy.Rect) =
  let now = ui.gui.runtime.clock.read()
  ui.gui.runtime.debugOverlayPending = false
  ui.gui.runtime.debugPaintAt = now
  if not ui.gui.debug: return
  let fps = ui.gui.runtime.uiFps(now)
  ui.gui.runtime.debugPaintFps = fps
  ui.gui.runtime.pruneFlashes(now, FlashLife)
  let font = ui.font
  for flash in ui.gui.runtime.flashes:
    if not (flash.area.w > 0 and flash.area.h > 0): continue
    let life = 1'f32 - timedProgress(float32(now - flash.at), float32(FlashLife))
    let ink = reasonColor(flash.reason)
    if flash.reason == Descendant:
      artist.strokeRect(flash.area, ink.withAlpha(0.35 * life), 1)
      continue
    artist.fillRect(flash.area, ink.withAlpha(0.16 * life))
    artist.strokeRect(flash.area, ink.withAlpha(life), if flash.solo: 3'f32 else: 1.5'f32)
    if flash.area.h >= 14 and flash.area.w >= 40:
      font.drawWidgetText(artist, reasonLabel(flash.reason) & (if flash.solo: " solo" else: ""),
        rect(flash.area.x + 3, flash.area.y + 1, flash.area.w - 6, 13), 11, ink.withAlpha(life))
  let records = ui.gui.runtime.records
  if records.len > 0:
    let last = records[^1]
    if now - last.at < FlashLife:
      let life = 1'f32 - timedProgress(float32(now - last.at), float32(FlashLife))
      for area in last.damage:
        artist.strokeRect(area, color(1, 0.2, 0.3, life), 1)
  let panel = rect(viewport.x + viewport.w - 330, viewport.y + viewport.h - 150, 318, 138)
  artist.fillRoundedRect(panel, 8, color(0.02, 0.03, 0.05, 0.86))
  artist.strokeRoundedRect(panel, 8, color(1, 1, 1, 0.25), 1)
  let text = color(0.92, 0.94, 0.98)
  let muted = color(0.6, 0.65, 0.72)
  var lines: seq[string]
  if records.len > 0:
    let last = records[^1]
    lines.add &"frame {last.frame}   work {last.work.float / 1e6:.2f} ms   regions {ui.gui.runtime.regionCount}"
    lines.add &"ran {last.runs}   skipped {last.skips}   solo {last.solo}   relayout {last.relayouts}"
    lines.add (if last.full: "damage: full repaint"
               elif last.damage.len == 0: "damage: none"
               else: &"damage: {last.damage.len} rect" & (if last.damage.len > 1: "s" else: ""))
  else:
    lines.add "Waiting for widget work"
  lines.insert(&"UI FPS {fps}", 0)
  for i, line in lines:
    font.drawWidgetText(artist, line, rect(panel.x + 10, panel.y + 6 + i.float32 * 18,
      panel.w - 20, 18), 13, if i == 0: text else: muted)
  var x = panel.x + 10
  for reason in [TimerTick, InputEvent, DepsChanged, Invalidated, NewRegion, ParentRan, Descendant]:
    let label = reasonLabel(reason)
    artist.fillRect(rect(x, panel.y + 84, 8, 8), reasonColor(reason))
    font.drawWidgetText(artist, label, rect(x + 11, panel.y + 78, 60, 18), 11, muted)
    x += 14 + font.textWidth(label, 11) + 4
  let graph = rect(panel.x + 10, panel.y + 102, panel.w - 20, 28)
  artist.fillRect(graph, color(1, 1, 1, 0.05))
  let shown = min(records.len, 60)
  let barWidth = graph.w / 60
  for i in 0 ..< shown:
    let record = records[records.len - shown + i]
    let height = min(graph.h, 6 + 10 * ln(1 + record.runs.float32 + record.solo.float32))
    var ink = color(0.65, 0.65, 0.7)
    for reason in [InputEvent, TimerTick, DepsChanged, Invalidated, NewRegion, Resized, Settled]:
      if reason in record.reasons:
        ink = reasonColor(reason)
        break
    if record.damage.len == 0 and not record.full: ink = ink.withAlpha(0.35)
    artist.fillRect(rect(graph.x + i.float32 * barWidth + 0.5, graph.y + graph.h - height,
      max(1, barWidth - 1), height), ink)
