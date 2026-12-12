import std/[sequtils, strutils, unittest]
import nifkit
import niftree
import ellipse/drivers
import ellipse/ui/widgets

registerVendoredDrivers()

proc parse(path, source: string): ParseResult =
  parseSource(ParseInput(path: path, source: source, stage: Parse,
    limits: defaultCodecLimits()))

proc roundtrip(path, source: string): ParseResult =
  let r1 = parse(path, source)
  check r1.diagnostics.len == 0
  check not r1.tree.isNil
  let d = driverForPath(path)
  check not d.isNil
  check not d.render.isNil
  check not d.schema.isNil
  let errs = validateStrict(r1.tree, d.schema())
  check errs.len == 0
  let rendered = renderSource(d, r1.tree)
  let r2 = parse(path, rendered)
  check r2.diagnostics.len == 0
  check sameTree(r1.tree, r2.tree)
  r1

suite "vendored drivers":
  test "markdown basics":
    let src = "# Title\n\nHello world\nthis continues.\n\n- one\n- two\n\n```nim\necho 1\n```\n\n> quoted\n\n---\n"
    let r = roundtrip("a.md", src)
    check r.tree.nodeType == "document"
    check r.tree.children.len == 6
    check r.tree.children[0].nodeType == "heading"
    check r.tree.children[1].nodeType == "paragraph"
    check r.tree.children[2].nodeType == "list"
    check r.tree.children[3].nodeType == "codeblock"
    check r.tree.children[4].nodeType == "blockquote"
    check r.tree.children[5].nodeType == "thematicBreak"

  test "markdown setext and cursor rejects bad tag":
    let r = parse("a.md", "Title\n=====\n\nBody\n")
    check r.diagnostics.len == 0
    check r.tree.children[0].nodeType == "heading"
    let d = driverForPath("a.md")
    let c = newCursor(r.tree, d)
    check c.downFirst()
    var rejected = false
    try:
      c.setTag("bogus")
    except EditorError:
      rejected = true
    check rejected
    check c.current.nodeType == "heading"

  test "toml basics":
    let src = "title = \"x\"\ncount = 3\npi = 3.14\nflags = [true, false]\n[owner]\nname = \"Ada\"\n"
    let r = roundtrip("a.toml", src)
    check r.tree.children.len == 6

  test "toml dotted keys and inline table":
    let src = "a.b = 1\npoint = {x = 1, y = 2}\n"
    let r = roundtrip("a.toml", src)
    check r.tree.children.len == 2

  test "csv basics":
    let r = roundtrip("a.csv", "name,age\nAda,36\n\"Bo, b\",7\n")
    check r.tree.children[0].children.len == 3
    let row2 = r.tree.children[0].children[2]
    check row2.children[0].text == "Bo, b"

  test "csv render quotes":
    let r = parse("a.csv", "a,b\n")
    let d = driverForPath("a.csv")
    check renderSource(d, r.tree) == "a,b\n"

  test "nim decl spans include the keyword":
    let src = "var a = 1\nlet b = 2\nconst c = 3\ntype T = object\n  x: int\n"
    let r = parse("a.nim", src)
    check r.diagnostics.len == 0
    proc sliceOf(tag: string): string =
      for n in r.tree.descendants:
        if n.nodeType == tag and n.span.startByte >= 0:
          return src[n.span.startByte ..< n.span.endByte]
      ""
    check sliceOf("var") == "var a = 1"
    check sliceOf("let") == "let b = 2"
    check sliceOf("const") == "const c = 3"
    check sliceOf("type").startsWith("type T")

  test "json still registers through vendored":
    let r = roundtrip("a.json", "{\"a\": [1, true]}")
    check r.tree.nodeType == "object"

proc runsFor(path, source: string): seq[seq[TreeRun]] =
  let d = driverForPath(path)
  check not d.isNil
  let built = tryTreeEditor(d, path, source, defaultCodecLimits())
  check built.ok
  highlightRuns(built.state)

proc capAt(runs: seq[seq[TreeRun]]; line, col: int): string =
  if line < runs.len:
    for r in runs[line]:
      if col >= r.c0 and col < r.c1: return r.capture
  ""

suite "highlight runs":
  test "json keys, numbers, constants, punctuation":
    let runs = runsFor("a.json", "{\"key\": [1, true]}")
    check capAt(runs, 0, 0) == "@punctuation"
    check capAt(runs, 0, 1) == "@property"
    check capAt(runs, 0, 9) == "@number"
    check capAt(runs, 0, 12) == "@constant"

  test "toml dotted keys and values":
    let runs = runsFor("a.toml", "a.b = 1\n")
    check capAt(runs, 0, 0) == "@property"
    check capAt(runs, 0, 2) == "@property"
    check capAt(runs, 0, 4) == "@punctuation"
    check capAt(runs, 0, 6) == "@number"

  test "markdown heading, info string, code content":
    let runs = runsFor("a.md", "# Title\n\n```nim\necho 1\n```\n")
    check capAt(runs, 0, 2) == "@heading"
    check capAt(runs, 2, 3) == "@keyword"
    check capAt(runs, 3, 0) == "@string"

  test "csv header row and numeric cells":
    let runs = runsFor("a.csv", "name,age\nAda,36\n")
    check capAt(runs, 0, 0) == "@property"
    check capAt(runs, 0, 5) == "@property"
    check capAt(runs, 1, 0) == ""
    check capAt(runs, 1, 4) == "@number"

  test "nif definitions, strings, numbers":
    let runs = runsFor("a.nif", "(root :def \"s\" 42)\n")
    check capAt(runs, 0, 6) == "@property"
    check capAt(runs, 0, 11) == "@string"
    check capAt(runs, 0, 15) == "@number"

  test "nim keywords, def name, types, operators":
    let src = "proc foo(x: int): string =\n  let z = \"hi\" # c\n  if x > 0: return \"a\"\n"
    let runs = runsFor("a.nim", src)
    check capAt(runs, 0, 0) == "@keyword"
    check capAt(runs, 0, 5) == "@function"
    check capAt(runs, 0, 9) == "@variable"
    check capAt(runs, 0, 12) == "@type"
    check capAt(runs, 1, 2) == "@keyword"
    check capAt(runs, 1, 10) == "@string"
    check capAt(runs, 2, 2) == "@keyword"
    check capAt(runs, 2, 7) == "@operator"
    check capAt(runs, 2, 12) == "@keyword"
    check capAt(runs, 2, 19) == "@string"

  test "nim repeated string literals allocate successive occurrences":
    let runs = runsFor("a.nim", "proc f() =\n  echo \"x\" & \"x\"\n")
    let strs = runs[1].filterIt(it.capture == "@string")
    check strs.len == 2
    check strs[0].c0 == 7
    check strs[1].c0 == 13

