## The poll thread handles readiness only. Callbacks run on the UI thread.

import std/locks
when defined(posix): import std/posix
import sdl3

type
  FdCallback* = proc () {.closure.}
  FdWakeCallback* = proc(context: pointer) {.nimcall, gcsafe, raises: [].}

  PollFd {.pure.} = object
    fd: cint
    events, revents: int16

  Watcher = object
    fd: cint
    cb: FdCallback
    id: uint64
    events: int16

  PollWatch = object
    fd: cint
    id: uint64
    events, ready: int16

when defined(posix):
  proc cPoll(fds: pointer; nfds: culong; timeout: cint): cint {.
    importc: "poll", header: "<poll.h>".}

const
  fdWakeCode* = 0x46445757 ## "FDWW" user-event code for fdwatch wakes
  readable = 1'i16
  writable = 4'i16
  closed = 8'i16 or 16'i16 or 32'i16
  fdWatchIntervalMs* = 50
  maxWatchers = 16

var
  watchers: seq[Watcher] ## main thread only
  watchLock: Lock
  lockReady, watchStarted, stop: bool
  wakeType: uint32
  watchThread: Thread[void]
  pollWatches: array[maxWatchers, PollWatch]
  watchCount: int
  nextId: uint64
  wakePipe: array[2, cint]
  wakeCallback: FdWakeCallback
  wakeContext: pointer

proc ensureLock() =
  if not lockReady:
    initLock(watchLock)
    lockReady = true

proc setFdWakeCallback*(callback: FdWakeCallback; context: pointer) =
  ## Headless loops can signal their own event wait from the poll thread.
  ensureLock()
  withLock watchLock:
    wakeCallback = callback
    wakeContext = context

proc notifyReady() =
  withLock watchLock:
    if wakeCallback != nil: wakeCallback(wakeContext)
  if wakeType == 0: return
  var ev: Event
  ev.type = cast[EventType](wakeType)
  ev.user.code = fdWakeCode
  discard pushEvent(ev)

proc wakeFdWatch*() =
  if watchStarted: notifyReady()

proc interruptPoll() =
  when defined(posix):
    var b: byte
    discard posix.write(wakePipe[1], addr b, 1)

proc pollThread() {.thread.} =
  when defined(posix):
    var fds: array[maxWatchers + 1, PollFd]
    var ids: array[maxWatchers + 1, uint64]
    while true:
      var count = 1
      withLock watchLock:
        if stop: break
        fds[0] = PollFd(fd: wakePipe[0], events: readable)
        for i in 0 ..< watchCount:
          let watcher = pollWatches[i]
          if watcher.ready != 0: continue
          fds[count] = PollFd(fd: watcher.fd, events: watcher.events)
          ids[count] = watcher.id
          inc count
      if cPoll(addr fds[0], culong(count), -1) <= 0: continue
      if fds[0].revents != 0:
        var buf: array[64, byte]
        while posix.read(wakePipe[0], addr buf[0], buf.len) > 0: discard
      var woke = false
      withLock watchLock:
        for i in 1 ..< count:
          if fds[i].revents == 0: continue
          for slot in 0 ..< watchCount:
            if pollWatches[slot].id != ids[i]: continue
            let ready = fds[i].revents and (pollWatches[slot].events or closed)
            if ready != 0 and pollWatches[slot].ready == 0:
              pollWatches[slot].ready = ready
              woke = true
            break
      if woke: notifyReady()

proc ensureWatchThread(): bool =
  when defined(posix):
    if watchStarted: return true
    ensureLock()
    if posix.pipe(wakePipe) != 0: return false
    for fd in wakePipe:
      if posix.fcntl(fd, posix.F_SETFL, posix.O_NONBLOCK) != 0 or
          posix.fcntl(fd, posix.F_SETFD, posix.FD_CLOEXEC) != 0:
        for pipeFd in wakePipe: discard posix.close(pipeFd)
        return false
    wakeType = registerEvents(1)
    watchStarted = true
    createThread(watchThread, pollThread)
    true

proc watchFd*(fd: cint; cb: FdCallback): bool =
  if fd < 0 or cb == nil or not ensureWatchThread(): return false
  if watchers.len >= maxWatchers: return false
  for w in watchers:
    if w.fd == fd: return false
  inc nextId
  watchers.add Watcher(fd: fd, id: nextId, cb: cb, events: readable)
  withLock watchLock:
    pollWatches[watchCount] = PollWatch(fd: fd, id: nextId, events: readable)
    inc watchCount
  interruptPoll()
  true

proc watchWritable*(fd: cint; enabled: bool) =
  if not watchStarted: return
  let events = readable or (if enabled: writable else: 0'i16)
  for i, w in watchers:
    if w.fd != fd or w.events == events: continue
    watchers[i].events = events
    withLock watchLock:
      pollWatches[i].events = events
    interruptPoll()
    break

proc unwatchFd*(fd: cint) =
  if not watchStarted: return
  for i, w in watchers:
    if w.fd != fd: continue
    watchers.delete(i)
    withLock watchLock:
      dec watchCount
      for j in i ..< watchCount:
        pollWatches[j] = pollWatches[j + 1]
    interruptPoll()
    break

proc hasFdWatches*(): bool = watchers.len > 0

proc rescheduleFd*(fd: cint) =
  if not watchStarted: return
  withLock watchLock:
    for i in 0 ..< watchCount:
      if pollWatches[i].fd == fd:
        pollWatches[i].ready = readable
        break
  notifyReady()

proc runReadyFds*(discardWakeEvent = false) =
  if not watchStarted: return
  if discardWakeEvent and wakeType != 0:
    flushEvent(wakeType)
  var ready: seq[uint64]
  withLock watchLock:
    for i in 0 ..< watchCount:
      if pollWatches[i].ready != 0:
        ready.add pollWatches[i].id
        pollWatches[i].ready = 0
  for id in ready:
    for watcher in watchers:
      if watcher.id == id:
        let cb = watcher.cb
        cb()
        break
  if ready.len > 0: interruptPoll()

proc stopFdWatch*() =
  if not watchStarted: return
  withLock watchLock:
    stop = true
  interruptPoll()
  joinThread(watchThread)
  when defined(posix):
    for fd in wakePipe: discard posix.close(fd)
  watchStarted = false
  watchers.setLen(0)
  watchCount = 0
  stop = false
