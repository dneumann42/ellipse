## Windows stub for the poll-based fd watcher: readiness watching is
## unsupported (no pollable fds), registered callbacks never fire.

type
  FdCallback* = proc () {.closure.}
  FdWakeCallback* = proc(context: pointer) {.nimcall, gcsafe, raises: [].}

const
  FdWakeCode* = 0x46445757 ## "FDWW" user-event code for fdwatch wakes
  FdWatchIntervalMs* = 50

proc setFdWakeCallback*(callback: FdWakeCallback; context: pointer) = discard

proc wakeFdWatch*() = discard

proc watchFd*(fd: cint; cb: FdCallback): bool = false

proc watchWritable*(fd: cint; enabled: bool) = discard

proc unwatchFd*(fd: cint) = discard

proc hasFdWatches*(): bool = false

proc rescheduleFd*(fd: cint) = discard

proc runReadyFds*(discardWakeEvent = false) = discard

proc stopFdWatch*() = discard
