import std/[unittest, os, strutils]
import ellipse/uisnap/nimnif/nimnif

proc checkRoundtrip(src, label: string) =
  let canon = canonicalNim(src, label)
  let rt = roundtripNim(src, label)
  doAssert rt == canon, label & ": roundtrip differs from canonical"
  ## renderer line-fitting depends on input line info, so a single
  ## render is not a fixed point; two iterations must converge
  let canon2 = canonicalNim(rt, label)
  doAssert canonicalNim(canon2, label) == canon2,
    label & ": render does not converge in 2 iterations"

suite "nimnif roundtrip":
  test "samples":
    checkRoundtrip("echo 1 + 2\n", "a.nim")
    checkRoundtrip("import std/[strutils, sequtils]\n", "b.nim")
    checkRoundtrip("""
widget Foo(x: int, s = "hi") -> WidgetNode {.Region.}:
  Label(s, size = 26)
""", "c.nim")
    checkRoundtrip("""
proc bar(a: int): int =
  ## doc comment
  result = a * 2
func baz(): float32 = 16'f32
let t = (x: 1, y: 'c')
type P = object
  x, y: int
  z*: string
""", "d.nim")
    checkRoundtrip("""
if a == 1: echo "one"
elif a == 2: echo "two"
else: echo "other"
for i in 0 ..< 10: echo i
try: risky()
except CatchableError as e: echo e.msg
finally: cleanup()
""", "e.nim")

  test "corpus: gallery + playground sources":
    for f in ["apps/gallery/src/gallery.nim",
              "apps/gallery/src/gallery/views.nim",
              "apps/gallery/src/gallery/state.nim",
              "apps/playground/src/playground.nim",
              "apps/playground/src/playground/views.nim",
              "apps/playground/src/playground/state.nim",
              "src/ellipse/ui/widgets/button.nim",
              "src/ellipse/ui/widgets/label.nim",
              "src/ellipse/ui/widgets/table.nim",
              "src/ellipse/ui/widgets/tree.nim",
              "src/ellipse/ui/widgets/menu.nim",
              "src/ellipse/ui/widgets/dock.nim",
              "src/ellipse/ui/gui.nim",
              "src/ellipse/ui/widgetDsl.nim",
              "tests/testWidgetCatalog.nim"]:
      check fileExists(f)
      checkRoundtrip(readFile(f), f)

  test "errors reported, not raised by nimToNif":
    let (_, errors) = nimToNif("proc broken(:\n", "bad.nim")
    check errors.len > 0
