## Poll thread touches only shared fd/armed arrays, never GC memory;
## callbacks run on the main thread via runReadyFds. Unread fd re-fires.

import std/locks
import sdl3

type
  FdCallback* = proc () {.closure.}

  PollFd {.pure.} = object
    fd: cint
    events: int16
    revents: int16

  Watcher = object
    fd: cint
    cb: FdCallback

when defined(posix):
  proc cPoll(fds: pointer; nfds: culong; timeout: cint): cint {.
    importc: "poll", header: "<poll.h>".}
else:
  proc cPoll(fds: pointer; nfds: culong; timeout: cint): cint = 0

const
  fdWakeCode* = 0x46445757 ## "FDWW" user-event code for fdwatch wakes
  POLLIN = 1'i16
  fdWatchIntervalMs* = 50
  maxWatchers = 16

var
  watchers: seq[Watcher] ## main thread only (callbacks)
  watchLock: Lock
  lockReady = false
  watchStarted = false
  wakeType: uint32 = 0
  watchThread: Thread[void]
  shFds: ptr UncheckedArray[cint] = nil
  shArmed: ptr UncheckedArray[cint] = nil
  shCount: ptr cint = nil
  shStop: ptr cint = nil

proc wakeSdl() =
  if wakeType == 0: return
  var ev: Event
  ev.type = cast[EventType](wakeType)
  ev.user.code = fdWakeCode
  discard pushEvent(ev)

proc wakeFdWatch*() =
  ## push the fdwatch wake event from the main thread so a host blocked
  ## in its event wait runs ready-fd callbacks (and repaints) promptly.
  ## no-op until a watcher started the poll thread.
  wakeSdl()

proc pollThread() {.thread, gcsafe.} =
  var pollFds: array[maxWatchers, PollFd]
  while shStop == nil or shStop[] == 0:
    let count = shCount[]
    if count <= 0:
      discard cPoll(nil, 0, cint(fdWatchIntervalMs))
      continue
    for i in 0 ..< count:
      pollFds[i] = PollFd(fd: shFds[i], events: POLLIN, revents: 0)
    let ready = cPoll(addr pollFds[0], culong(count), cint(fdWatchIntervalMs))
    if ready > 0:
      var woke = false
      for i in 0 ..< count:
        if (pollFds[i].revents and POLLIN) != 0 and shArmed[i] == 0:
          shArmed[i] = 1
          woke = true
      if woke:
        wakeSdl()

proc syncShared() =
  for i, w in watchers:
    shFds[i] = w.fd
    shArmed[i] = 0
  shCount[] = cint(watchers.len)

proc ensureWatchThread() =
  if watchStarted: return
  if not lockReady:
    initLock(watchLock)
    lockReady = true
  shFds = cast[ptr UncheckedArray[cint]](allocShared0(maxWatchers * sizeof(cint)))
  shArmed = cast[ptr UncheckedArray[cint]](allocShared0(maxWatchers * sizeof(cint)))
  shCount = cast[ptr cint](allocShared0(sizeof(cint)))
  shStop = cast[ptr cint](allocShared0(sizeof(cint)))
  watchStarted = true
  wakeType = registerEvents(1)
  createThread(watchThread, pollThread)

proc watchFd*(fd: cint; cb: FdCallback): bool =
  when defined(posix):
    if fd < 0 or cb == nil: return false
    ensureWatchThread()
    withLock watchLock:
      if watchers.len >= maxWatchers: return false
      for w in watchers:
        if w.fd == fd: return false
      watchers.add Watcher(fd: fd, cb: cb)
      syncShared()
    result = true

proc unwatchFd*(fd: cint) =
  if not watchStarted: return
  withLock watchLock:
    var kept: seq[Watcher] = @[]
    for w in watchers:
      if w.fd != fd: kept.add w
    watchers = kept
    syncShared()

proc hasFdWatches*(): bool = watchers.len > 0

proc runReadyFds*(discardWakeEvent = false) =
  if not watchStarted: return
  if discardWakeEvent and wakeType != 0:
    # Headless hosts dispatch directly and have no SDL event consumer.
    flushEvent(wakeType)
  var ready: seq[FdCallback] = @[]
  withLock watchLock:
    for i, w in watchers:
      if shArmed[i] != 0:
        shArmed[i] = 0
        ready.add w.cb
  for cb in ready:
    cb()

proc stopFdWatch*() =
  if not watchStarted: return
  shStop[] = 1
  joinThread(watchThread)
  watchStarted = false
  withLock watchLock:
    watchers.setLen(0)
    syncShared()
  shStop[] = 0
