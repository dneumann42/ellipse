import ellipse/platform/layershell

doAssert anchorFor(Edge.Top, true) == 1 + 4 + 8
doAssert anchorFor(Edge.Top, false) == 1
doAssert anchorFor(Edge.Left, true) == 4 + 1 + 2
doAssert anchorFor(Edge.Right, false) == 8

let cfg = LayerConfig(enabled: true, edge: Edge.Top, thickness: 32)
doAssert requestSize(cfg) == (0'i32, 32'i32)

let cfg2 = LayerConfig(edge: Edge.Left, thickness: 48, length: 200)
doAssert requestSize(cfg2) == (48'i32, 200'i32)

let cfg3 = LayerConfig(edge: Edge.Bottom, thickness: 24, length: 640)
doAssert requestSize(cfg3) == (640'i32, 24'i32)

echo "layershell config ok"
