## Aseprite textures: a composited frame (see aseprite.nim) uploaded as a
## Texture2D, the same shape loadTexture gives a PNG. The resource manager
## routes .ase/.aseprite Texture2D resources here (resources.nim), so
## load/addTexture2D, packs and async loads work on Aseprite files directly;
## these procs are the same loader without a ResourceManager.

import std/[os, strutils]

import ./drawing/artist2d
import ./aseprite

export aseprite

type
  AsepriteTextureParams* = object
    filter*: FilterMode
    frame*: int

proc isAsepritePath*(path: string): bool =
  ## Whether path names an Aseprite file, by extension.
  path.splitFile.ext.toLowerAscii in [".ase", ".aseprite"]

proc failParams(msg: string) {.noreturn.} =
  raise newException(AsepriteError, msg)

proc parseAsepriteTextureParams*(params: string): AsepriteTextureParams =
  ## The filter=linear|nearest and frame=N params of an Aseprite
  ## Texture2D resource. Defaults match every other Texture2D: Linear,
  ## frame 0 -- pixel art usually wants filter=nearest.
  result = AsepriteTextureParams(filter: Linear, frame: 0)
  if params.len == 0:
    return
  for part in params.split(';'):
    let trimmed = part.strip()
    if trimmed.len == 0:
      continue
    let eq = trimmed.find('=')
    if eq < 0:
      failParams("Bad Aseprite texture params '" & params &
        "'; expected filter=linear|nearest and/or frame=N")
    let pname = trimmed[0 ..< eq].strip().toLowerAscii()
    let value = trimmed[eq + 1 .. ^1].strip().toLowerAscii()
    case pname
    of "filter":
      case value
      of "linear": result.filter = Linear
      of "nearest": result.filter = Nearest
      else:
        failParams("Bad Aseprite texture filter '" & value &
          "'; expected linear|nearest")
    of "frame":
      try:
        result.frame = parseInt(value)
      except ValueError:
        failParams("Bad Aseprite texture frame '" & value & "'; expected a number")
      if result.frame < 0:
        failParams("Bad Aseprite texture frame '" & value & "'; expected 0 or more")
    else:
      failParams("Unknown Aseprite texture param '" & pname & "' in '" &
        params & "'; supported: filter, frame")

proc toTexture*(artist: Artist2D; sprite: AsepriteFile; frame = 0;
                filter = Linear): Texture2D =
  ## One composited frame of a parsed sprite as an uploaded texture.
  if sprite.width <= 0 or sprite.height <= 0:
    raise newException(AsepriteError,
      sprite.path & ": sprite has no image (" & $sprite.width & "x" & $sprite.height & ")")
  artist.createTexture(int(sprite.width), int(sprite.height),
                       sprite.renderFrameRgba(frame), filter)

proc loadAsepriteTexture*(artist: Artist2D; path: string; frame = 0;
                          filter = Linear): Texture2D =
  ## The Aseprite file at path, frame frame composited, as a texture.
  artist.toTexture(loadAseprite(path), frame, filter)

proc loadAsepriteTexture*(artist: Artist2D; data: openArray[uint8];
                          origin = ""; frame = 0;
                          filter = Linear): Texture2D =
  ## As above, from bytes already in memory; origin names the source in
  ## error messages.
  artist.toTexture(parseAseprite(data, origin), frame, filter)

proc loadAsepriteTextureFromSpec*(artist: Artist2D; path: string;
                                  params: string): Texture2D =
  ## loadAsepriteTexture as the resource manager drives it: params is the
  ## spec's parameter string (filter=, frame=).
  let parsed = parseAsepriteTextureParams(params)
  artist.loadAsepriteTexture(path, parsed.frame, parsed.filter)

proc loadAsepriteTextureRawFromSpec*(artist: Artist2D; path: string;
                                     params: string; raw: string): Texture2D =
  ## The raw-bytes form of loadAsepriteTextureFromSpec, for async loads,
  ## whose worker has already read the file into memory.
  let parsed = parseAsepriteTextureParams(params)
  var data = newSeq[uint8](raw.len)
  for i, ch in raw:
    data[i] = uint8(ch)
  artist.loadAsepriteTexture(data, path, parsed.frame, parsed.filter)