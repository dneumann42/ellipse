import std/unittest
import ellipse/platform/audio

suite "fake audio device":
  test "queue play pause seek and the virtual clock are deterministic":
    let device = newFakeAudioDevice(AudioSpec(sampleRate: 8000, channels: 1,
      format: AudioSampleFormat.S16LE))
    check device.isAvailable
    check device.positionSamples == 0
    check device.queuePcm([0'u8, 0, 1, 0, 2, 0, 3, 0])
    check device.queuedSamples == 4
    check not device.advanceFake(1)
    check device.play
    check device.isPlaying
    check device.advanceFake(3)
    check device.positionSamples == 3
    check device.queuedSamples == 1
    check device.pause
    check not device.isPlaying
    check not device.advanceFake(1)
    check device.positionSamples == 3
    check device.seek(1)
    check device.positionSamples == 1
    check device.queuedSamples == 0
    check device.queuePcm([0'u8, 0, 0, 0])
    check device.queuedSamples == 2
    check device.seek(99)
    check device.positionSamples == 99
    check device.queuedSamples == 0
    check device.seek(2)
    check device.setGain(2.0'f32)
    check device.gain == 1.0'f32
    check device.setGain(0.25'f32)
    check device.gain == 0.25'f32
    device.close
    check not device.isAvailable
    check not device.queuePcm([0'u8, 0])

  test "partial frames and invalid specs are refused":
    let device = newFakeAudioDevice(AudioSpec(sampleRate: 8000, channels: 2,
      format: AudioSampleFormat.S16LE))
    check not device.queuePcm([0'u8, 0, 0])
    check device.queuedSamples == 0
    let invalid = newFakeAudioDevice(AudioSpec(sampleRate: 0, channels: 1,
      format: AudioSampleFormat.S16LE))
    check not invalid.isAvailable
    check invalid.error.len > 0
    let unavailable = newFakeAudioDevice(AudioSpec(sampleRate: 8000, channels: 1,
      format: AudioSampleFormat.U8), available = false)
    check not unavailable.isAvailable
    check unavailable.error.len > 0

suite "sdl audio device":
  test "construction never crashes headless and failure stays unavailable":
    let invalid = newSdlAudioDevice(AudioSpec(sampleRate: 0, channels: 1,
      format: AudioSampleFormat.S16LE))
    check not invalid.isAvailable
    check invalid.error.len > 0
    let device = newSdlAudioDevice(AudioSpec(sampleRate: 8000, channels: 1,
      format: AudioSampleFormat.S16LE))
    if device.isAvailable:
      check device.queuePcm([0'u8, 0, 0, 0])
      check device.seek(0)
      check device.queuePcm([0'u8, 0, 0, 0])
      check device.play
      check device.pause
      check not device.isPlaying
      device.close
      device.close
      check not device.isAvailable
    else:
      check device.error.len > 0
      check not device.queuePcm([0'u8, 0])
      check not device.play
      device.close