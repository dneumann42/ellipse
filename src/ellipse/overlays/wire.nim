import std/[json, jsonutils]
import ../streaming/codec
import ../streaming/protocol
import ./types

export protocol

const
  OverlayProtocol = "ellipse-overlay/4"
  MaxOverlayPixels* = (MaxPayload - 1024) div 4

proc command*(spec: OverlayWindowSpec): seq[byte] =
  encodeMessage(MessageKind.Configure, 0, encodeText($toJson(spec)))

## Configuration JSON tolerates missing and extra keys on the same
## protocol version.
proc jField(j: JsonNode; k: string): JsonNode =
  if j != nil and j.kind == JObject and j.hasKey(k): j[k] else: nil

proc jStr(j: JsonNode; k: string): string =
  let v = jField(j, k)
  if v != nil and v.kind == JString: v.getStr else: ""

proc jInt(j: JsonNode; k: string): int =
  let v = jField(j, k)
  if v != nil and v.kind == JInt: v.getInt else: 0

proc jBool(j: JsonNode; k: string): bool =
  let v = jField(j, k)
  v != nil and v.kind == JBool and v.getBool

proc decodeSpec*(message: WireMessage): OverlayWindowSpec =
  let j = parseJson(decodeText(message.payload))
  result = OverlayWindowSpec(monitor: j.jStr("monitor"), title: j.jStr("title"),
    parentHandle: j.jStr("parentHandle"),
    x: int32(j.jInt("x")), y: int32(j.jInt("y")),
    width: int32(j.jInt("width")), height: int32(j.jInt("height")),
    requireExact: j.jBool("requireExact"), modal: j.jBool("modal"),
    passThrough: j.jBool("passThrough"), preferLayer: j.jBool("preferLayer"),
    windowed: j.jBool("windowed"), resizable: j.jBool("resizable"),
    onTop: j.jBool("onTop"), fullscreen: j.jBool("fullscreen"))
  let drag = j.jField("drag")
  result.drag = OverlayDragArea(left: int32(drag.jInt("left")),
    top: int32(drag.jInt("top")), right: int32(drag.jInt("right")),
    height: int32(drag.jInt("height")))

proc hello*(): seq[byte] =
  encodeMessage(MessageKind.Hello, 0, encodeText(OverlayProtocol))

proc checkHello*(message: WireMessage) =
  if message.kind != MessageKind.Hello or decodeText(message.payload) != OverlayProtocol:
    raise newException(StreamError, "Incompatible Ellipse overlay helper")

proc statusPacket*(status: OverlayStatus): seq[byte] =
  encodeMessage(MessageKind.Configure, 0, encodeText($toJson(status)))

proc decodeStatus*(message: WireMessage): OverlayStatus =
  let j = parseJson(decodeText(message.payload))
  result = OverlayStatus(placement: OverlayPlacement(j.jInt("placement")),
    detail: j.jStr("detail"), monitor: j.jStr("monitor"), width: int32(j.jInt("width")),
    height: int32(j.jInt("height")))

proc windowActionPacket*(action: string): seq[byte] =
  encodeMessage(MessageKind.WindowAction, 0, encodeText(action))

proc decodeWindowAction*(message: WireMessage): string =
  decodeText(message.payload)

proc framePacket*(width, height: int; pixels: openArray[byte]): seq[byte] =
  encodeFrameMessage(0, [DeviceRect(w: uint32(width), h: uint32(height))], pixels)

proc decodePixels*(message: WireMessage): FrameMsg =
  result = decodeFramePayload(message.seq, message.payload)
  if result.rects.len != 1:
    raise newException(StreamError, "Invalid overlay frame")
  let area = result.rects[0]
  if area.x != 0 or area.y != 0 or area.w == 0 or area.h == 0 or
      area.w > MaxOverlayPixels.uint32 or area.h > MaxOverlayPixels.uint32 div area.w:
    raise newException(StreamError, "Invalid overlay frame dimensions")
  if result.codec == CodecRaw:
    if int(area.w * area.h * 4) != result.pixels.len:
      raise newException(StreamError, "Invalid overlay frame dimensions")
  else:
    try:
      result.pixels = codec.decodePixels(result.codec, result.pixels, int(area.w * area.h * 4))
    except CatchableError as error:
      raise newException(StreamError, error.msg)
