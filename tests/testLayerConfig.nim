import ellipse/platform/layershell

doAssert anchorFor(edgeTop, true) == 1 + 4 + 8
doAssert anchorFor(edgeTop, false) == 1
doAssert anchorFor(edgeLeft, true) == 4 + 1 + 2
doAssert anchorFor(edgeRight, false) == 8

let cfg = LayerConfig(enabled: true, edge: edgeTop, thickness: 32)
doAssert requestSize(cfg) == (0'i32, 32'i32)

let cfg2 = LayerConfig(edge: edgeLeft, thickness: 48, length: 200)
doAssert requestSize(cfg2) == (48'i32, 200'i32)

let cfg3 = LayerConfig(edge: edgeBottom, thickness: 24, length: 640)
doAssert requestSize(cfg3) == (640'i32, 24'i32)

echo "layershell config ok"
