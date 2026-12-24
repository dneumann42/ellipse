import sdl3 except AudioSpec

type
  AudioSampleFormat* {.pure.} = enum
    S16LE, U8, F32LE
  AudioSpec* = object
    sampleRate*: int
    channels*: int
    format*: AudioSampleFormat
  AudioBackendKind* {.pure.} = enum
    Sdl, Fake
  AudioDevice* = ref object
    backend*: AudioBackendKind
    spec*: AudioSpec
    available*: bool
    playing*: bool
    gain*: float32
    error*: string
    fakeBuffer*: seq[uint8]
    fakeBufferStartFrame*: int64
    fakePositionFrame*: int64
    sdlStream*: AudioStream
    sdlDevice*: AudioDeviceID
    sdlSeekFrame*: int64
    sdlPutFrames*: int64

proc sampleFormatBytes*(format: AudioSampleFormat): int =
  case format
  of AudioSampleFormat.S16LE: 2
  of AudioSampleFormat.U8: 1
  of AudioSampleFormat.F32LE: 4

proc validAudioSpec*(spec: AudioSpec): bool =
  spec.sampleRate >= 1 and spec.sampleRate <= 384000 and
    spec.channels >= 1 and spec.channels <= 2

proc audioFrameBytes*(spec: AudioSpec): int =
  sampleFormatBytes(spec.format) * max(1, spec.channels)

proc toSdlFormat(format: AudioSampleFormat): sdl3.AudioFormat =
  case format
  of AudioSampleFormat.S16LE: AUDIO_S16LE
  of AudioSampleFormat.U8: AUDIO_U8
  of AudioSampleFormat.F32LE: AUDIO_F32LE

proc newFakeAudioDevice*(spec: AudioSpec, available = true): AudioDevice =
  result = AudioDevice(backend: AudioBackendKind.Fake, spec: spec,
    available: available and validAudioSpec(spec), gain: 1'f32)
  if not validAudioSpec(spec):
    result.error = "invalid audio spec"
  elif not available:
    result.error = "fake audio device unavailable"

proc destroySdlHandles(device: AudioDevice) =
  if device.sdlStream != nil:
    destroyAudioStream(device.sdlStream)
    device.sdlStream = nil
  if device.sdlDevice != 0:
    closeAudioDevice(device.sdlDevice)
    device.sdlDevice = 0

proc newSdlAudioDevice*(spec: AudioSpec): AudioDevice =
  result = AudioDevice(backend: AudioBackendKind.Sdl, spec: spec, gain: 1'f32)
  if not validAudioSpec(spec):
    result.error = "invalid audio spec"
    return
  if not initSubSystem(INIT_AUDIO):
    result.error = $getError()
    return
  var sdlSpec = sdl3.AudioSpec(format: toSdlFormat(spec.format),
    channels: cint(spec.channels), freq: cint(spec.sampleRate))
  result.sdlDevice = openAudioDevice(AUDIO_DEVICE_DEFAULT_PLAYBACK, nil)
  if result.sdlDevice == 0:
    result.error = $getError()
    return
  result.sdlStream = createAudioStream(addr sdlSpec, addr sdlSpec)
  if result.sdlStream == nil:
    result.error = $getError()
    destroySdlHandles(result)
    return
  if not bindAudioStream(result.sdlDevice, result.sdlStream):
    result.error = $getError()
    destroySdlHandles(result)
    return
  discard pauseAudioStreamDevice(result.sdlStream)
  discard setAudioStreamGain(result.sdlStream, 1.0'f32)
  result.available = true

proc isAvailable*(device: AudioDevice): bool =
  device != nil and device.available

proc isPlaying*(device: AudioDevice): bool =
  device != nil and device.available and device.playing

proc fakeBufferedFrames(device: AudioDevice): int64 =
  if device.fakeBuffer.len == 0:
    0
  else:
    int64(device.fakeBuffer.len div audioFrameBytes(device.spec))

proc queuePcm*(device: AudioDevice, data: openArray[uint8]): bool =
  if not device.isAvailable or data.len == 0:
    return false
  let frameBytes = audioFrameBytes(device.spec)
  if frameBytes <= 0 or data.len mod frameBytes != 0:
    return false
  if device.backend == AudioBackendKind.Fake:
    let bufferedEnd = device.fakeBufferStartFrame + device.fakeBufferedFrames
    if device.fakeBuffer.len == 0 or device.fakePositionFrame >= bufferedEnd:
      device.fakeBuffer.setLen(0)
      device.fakeBufferStartFrame = device.fakePositionFrame
    for value in data:
      device.fakeBuffer.add value
    return true
  if device.sdlStream == nil:
    return false
  if not putAudioStreamData(device.sdlStream, cast[pointer](unsafeAddr data[0]),
      cint(data.len)):
    device.error = $getError()
    return false
  device.sdlPutFrames += int64(data.len div frameBytes)
  true

proc play*(device: AudioDevice): bool =
  if not device.isAvailable:
    return false
  if device.backend == AudioBackendKind.Sdl:
    if device.sdlStream == nil:
      return false
    if not resumeAudioStreamDevice(device.sdlStream):
      device.error = $getError()
      return false
    discard resumeAudioDevice(device.sdlDevice)
  device.playing = true
  true

proc pause*(device: AudioDevice): bool =
  if device == nil:
    return false
  if device.backend == AudioBackendKind.Sdl and device.sdlStream != nil:
    discard pauseAudioStreamDevice(device.sdlStream)
  device.playing = false
  device.available

proc seek*(device: AudioDevice, sampleFrame: int64): bool =
  if not device.isAvailable:
    return false
  let target = max(0'i64, sampleFrame)
  if device.backend == AudioBackendKind.Fake:
    device.fakeBuffer.setLen(0)
    device.fakeBufferStartFrame = target
    device.fakePositionFrame = target
    return true
  if device.sdlStream == nil:
    return false
  if not clearAudioStream(device.sdlStream):
    device.error = $getError()
    return false
  device.sdlSeekFrame = target
  device.sdlPutFrames = 0
  true

proc queuedSamples*(device: AudioDevice): int64 =
  if device == nil:
    return 0
  if device.backend == AudioBackendKind.Fake:
    let bufferedEnd = device.fakeBufferStartFrame + device.fakeBufferedFrames
    return max(0'i64, bufferedEnd - device.fakePositionFrame)
  if device.sdlStream == nil:
    return 0
  let queuedBytes = getAudioStreamQueued(device.sdlStream)
  let frameBytes = audioFrameBytes(device.spec)
  if queuedBytes <= 0 or frameBytes <= 0:
    0
  else:
    int64(queuedBytes div frameBytes)

proc positionSamples*(device: AudioDevice): int64 =
  if device == nil:
    return 0
  if device.backend == AudioBackendKind.Fake:
    return device.fakePositionFrame
  if device.sdlStream == nil:
    return device.sdlSeekFrame
  let consumed = max(0'i64, device.sdlPutFrames - device.queuedSamples)
  device.sdlSeekFrame + consumed

proc advanceFake*(device: AudioDevice, sampleFrames: int64): bool =
  if device == nil or device.backend != AudioBackendKind.Fake or
      not device.available or not device.playing or sampleFrames <= 0:
    return false
  let bufferedEnd = device.fakeBufferStartFrame + device.fakeBufferedFrames
  device.fakePositionFrame = min(bufferedEnd,
    device.fakePositionFrame + sampleFrames)
  true

proc setGain*(device: AudioDevice, gain: float32): bool =
  if not device.isAvailable:
    return false
  device.gain = clamp(gain, 0'f32, 1'f32)
  if device.backend == AudioBackendKind.Sdl and device.sdlStream != nil:
    if not setAudioStreamGain(device.sdlStream, cfloat(device.gain)):
      device.error = $getError()
      return false
  true

proc close*(device: AudioDevice) =
  if device == nil:
    return
  device.playing = false
  if device.backend == AudioBackendKind.Sdl:
    destroySdlHandles(device)
  else:
    device.fakeBuffer.setLen(0)
    device.fakeBufferStartFrame = 0
    device.fakePositionFrame = 0
  device.available = false
