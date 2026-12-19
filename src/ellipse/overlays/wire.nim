import std/[json, jsonutils]
import ../streaming/protocol
import ./types

export protocol

const
  overlayProtocol = "ellipse-overlay/3"
  maxOverlayPixels* = (maxPayload - 1024) div 4

proc command*(spec: OverlayWindowSpec): seq[byte] =
  encodeMessage(mkConfigure, 0, encodeText($toJson(spec)))

proc decodeSpec*(message: WireMessage): OverlayWindowSpec =
  parseJson(decodeText(message.payload)).jsonTo(OverlayWindowSpec)

proc hello*(): seq[byte] =
  encodeMessage(mkHello, 0, encodeText(overlayProtocol))

proc checkHello*(message: WireMessage) =
  if message.kind != mkHello or decodeText(message.payload) != overlayProtocol:
    raise newException(StreamError, "Incompatible Ellipse overlay helper")

proc statusPacket*(status: OverlayStatus): seq[byte] =
  encodeMessage(mkConfigure, 0, encodeText($toJson(status)))

proc decodeStatus*(message: WireMessage): OverlayStatus =
  parseJson(decodeText(message.payload)).jsonTo(OverlayStatus)

proc windowActionPacket*(action: string): seq[byte] =
  encodeMessage(mkWindowAction, 0, encodeText(action))

proc decodeWindowAction*(message: WireMessage): string =
  decodeText(message.payload)

proc framePacket*(width, height: int; pixels: openArray[byte]): seq[byte] =
  encodeMessage(mkFrame, 0,
    encodeFramePayload(0, [DeviceRect(w: uint32(width), h: uint32(height))], pixels))

proc decodePixels*(message: WireMessage): FrameMsg =
  result = decodeFramePayload(message.seq, message.payload)
  if result.codec != 0 or result.rects.len != 1:
    raise newException(StreamError, "Invalid overlay frame")
  let area = result.rects[0]
  if area.x != 0 or area.y != 0 or area.w == 0 or area.h == 0 or
      area.w > maxOverlayPixels.uint32 or area.h > maxOverlayPixels.uint32 div area.w or
      int(area.w * area.h * 4) != result.pixels.len:
    raise newException(StreamError, "Invalid overlay frame dimensions")
