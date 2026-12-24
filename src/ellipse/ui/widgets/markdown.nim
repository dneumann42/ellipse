import std/[strutils, unicode]
import ./[context, label, linearContainers, tooltip]

## Markdown-lite renderer: `#`/`##`/`###` headings, `- ` bullets,
## wrapped paragraphs, blank-line spacing. `**bold**` markers and
## backticks are stripped. Heights are exact (see markdownHeight)
## so callers can size a scroll viewport from the same text.

type
  MdKind = enum
    MdHeading1, MdHeading2, MdHeading3, MdBullet, MdParagraph, MdGap

  MdLine = object
    kind: MdKind
    text: string

proc mdPlan(text: string): seq[MdLine] =
  for raw in text.splitLines():
    let line = raw.replace("**", "").replace("`", "")
    if line.strip().len == 0:
      result.add MdLine(kind: MdGap)
    elif line.startsWith("### "):
      result.add MdLine(kind: MdHeading3, text: line[4 .. ^1])
    elif line.startsWith("## "):
      result.add MdLine(kind: MdHeading2, text: line[3 .. ^1])
    elif line.startsWith("# "):
      result.add MdLine(kind: MdHeading1, text: line[2 .. ^1])
    elif line.startsWith("- "):
      result.add MdLine(kind: MdBullet, text: line[2 .. ^1])
    else:
      result.add MdLine(kind: MdParagraph, text: line)

proc mdLineHeight(line: MdLine; width: float32; font: WidgetFont): float32 =
  case line.kind
  of MdHeading1: 28'f32
  of MdHeading2: 24'f32
  of MdHeading3: 22'f32
  of MdGap: 6'f32
  of MdBullet:
    float32(wrapTipText(font, line.text, 13, max(1'f32, width - 14)).len) * 21'f32
  of MdParagraph:
    float32(wrapTipText(font, line.text, 13, width).len) * 21'f32

proc markdownHeight*(text: string; width: float32; font: WidgetFont): float32 =
  ## total rendered height of `text` at `width` with `font`, matching
  ## the Markdown widget exactly
  for line in mdPlan(text):
    result += mdLineHeight(line, width, font)

proc markdownNode*(text: string; width: float32): WidgetNode =
  ## plain-proc form: a column of labels in the ambient ui, no region
  ## of its own (the Markdown widget wraps this in a region)
  var rows: seq[WidgetNode]
  for line in mdPlan(text):
    case line.kind
    of MdGap:
      let gap = currentUi().build:
        box(WidgetId(), height = 6'px)
      rows.add gap
    of MdHeading1:
      rows.add Label(line.text, size = 17, height = 28)
    of MdHeading2:
      rows.add Label(line.text, size = 15, height = 24)
    of MdHeading3:
      rows.add Label(line.text, size = 14, height = 22)
    of MdBullet:
      var cells: seq[WidgetNode]
      for wrapped in wrapTipText(currentUi().font, line.text, 13,
          max(1'f32, width - 14)):
        cells.add Label(wrapped, size = 13, height = 21)
      let marker = currentUi().build:
        box(WidgetId(), width = px(14), height = 21'px):
          textPaint("-", 13, theme.text, insetArea(2, 0, 0, 0))
      rows.add Row([marker, Column(cells, gap = 0'px,
        width = px(max(1'f32, width - 14)), align = AlignStart)],
        gap = 0'px, align = AlignStart)
    of MdParagraph:
      for wrapped in wrapTipText(currentUi().font, line.text, 13, width):
        rows.add Label(wrapped, size = 13, height = 21)
  Column(rows, gap = 0'px, width = px(width), align = AlignStart)

widget Markdown(text: string, width: float32) -> WidgetNode {.category = "content", Region.}:
  ## markdown-lite article at a fixed width; pair with markdownHeight
  ## and a scroll viewport (scrollView) for long articles
  markdownNode(text, width)
