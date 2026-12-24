import ./protocol

type
  SockaddrUn {.pure.} = object
    family: uint16
    path: array[108, cchar]

  PollFd {.pure.} = object
    fd: cint
    events: int16
    revents: int16

  UCred {.pure.} = object
    pid: cint
    uid: cuint
    gid: cuint

  RecvResult* = enum
    Data, Eagain, Eof

proc cSocket(domain, ty, protocol: cint): cint {.
  importc: "socket", header: "<sys/socket.h>".}
proc cBind(fd: cint; sockAddr: pointer; len: cuint): cint {.
  importc: "bind", header: "<sys/socket.h>".}
proc cListen(fd, backlog: cint): cint {.
  importc: "listen", header: "<sys/socket.h>".}
proc cAccept(fd: cint; sockAddr: pointer; len: ptr cuint): cint {.
  importc: "accept", header: "<sys/socket.h>".}
proc cConnect(fd: cint; sockAddr: pointer; len: cuint): cint {.
  importc: "connect", header: "<sys/socket.h>".}
proc cPoll(fds: pointer; nfds: culong; timeout: cint): cint {.
  importc: "poll", header: "<poll.h>".}
proc cRecv(fd: cint; buf: pointer; len: csize_t; flags: cint): csize_t {.
  importc: "recv", header: "<sys/socket.h>".}
proc cSend(fd: cint; buf: pointer; len: csize_t; flags: cint): csize_t {.
  importc: "send", header: "<sys/socket.h>".}
proc cClose(fd: cint): cint {.importc: "close", header: "<unistd.h>".}
proc cShutdown(fd, how: cint): cint {.
  importc: "shutdown", header: "<sys/socket.h>".}
proc cUnlink(path: cstring): cint {.importc: "unlink", header: "<unistd.h>".}
proc cChmod(path: cstring; mode: cint): cint {.
  importc: "chmod", header: "<sys/stat.h>".}
proc cFcntl(fd, cmd, arg: cint): cint {.
  importc: "fcntl", header: "<fcntl.h>", varargs.}
proc cGetSockOpt(fd, level, optName: cint; optVal: pointer; optLen: ptr cuint): cint {.
  importc: "getsockopt", header: "<sys/socket.h>".}
proc cGetEuid(): cuint {.importc: "geteuid", header: "<unistd.h>".}
proc cStrError(err: cint): cstring {.importc: "strerror", header: "<string.h>".}
proc cErrno(): ptr cint {.importc: "__errno_location", header: "<errno.h>".}

const
  AfUnix = 1.cint
  SockStream = 1.cint
  SockNonblock = 0o4000.cint
  SockCloexec = 0o2000000.cint
  FDupfdCloexec = 1030.cint
  FGetfl = 3.cint
  FSetfl = 4.cint
  ONonblock = 0o4000.cint
  SolSocket = 1.cint
  SoPeerCred = 17.cint
  PollIn* = 1.int16
  PollOut* = 4.int16
  PollErr = 8.int16
  PollHup = 16.int16
  MsgNoSignal = 0x4000.cint
  ErrnoEagain = 11.cint
  Einter = 4.cint
  EconnReset = 104.cint
  EPIPE = 32.cint
  SockaddrLen = 110.cuint

proc errnoVal(): cint {.inline.} =
  cErrno()[]

proc errnoText(): string {.inline.} =
  $cStrError(errnoVal())

proc fail(op: string) {.noreturn.} =
  raise newException(StreamError, "stream socket " & op & " failed: " & errnoText())

proc fillAddr(path: string): ptr SockaddrUn =
  if path.len > 100:
    raise newException(StreamError, "stream socket path too long: " & path)
  result = cast[ptr SockaddrUn](alloc0(int(SockaddrLen)))
  result.family = uint16(AfUnix)
  for i, c in path:
    result.path[i] = cchar(c)

proc freeAddr(sockAddr: ptr SockaddrUn) {.inline.} =
  dealloc(sockAddr)

proc duplicateFd*(fd: cint): cint =
  result = cFcntl(fd, FDupfdCloexec, 0)
  if result < 0: fail("duplicate")

proc closeFd*(fd: cint) =
  if fd >= 0: discard cClose(fd)

proc shutdownFd*(fd: cint) =
  if fd >= 0: discard cShutdown(fd, 2)

proc setNonBlocking*(fd: cint) =
  let flags = cFcntl(fd, FGetfl, 0)
  if flags < 0: fail("fcntl getfl")
  if cFcntl(fd, FSetfl, flags or ONonblock) < 0: fail("fcntl setfl")

proc pollFd*(fd: cint; events: int16; timeoutMs: int): int16 =
  var pfd = PollFd(fd: fd, events: events)
  while true:
    let rc = cPoll(cast[pointer](addr pfd), 1, cint(timeoutMs))
    if rc >= 0: return pfd.revents
    if errnoVal() != Einter: fail("poll")

proc bindServer*(path: string): cint =
  discard cUnlink(path.cstring)
  let sockAddr = fillAddr(path)
  defer: freeAddr(sockAddr)
  result = cSocket(AfUnix, SockStream or SockNonblock or SockCloexec, 0)
  if result < 0: fail("create")
  if cBind(result, cast[pointer](sockAddr), SockaddrLen) != 0:
    let fd = result
    result = -1
    closeFd(fd)
    fail("bind " & path)
  discard cChmod(path.cstring, 0o600.cint)
  if cListen(result, 4) != 0:
    let fd = result
    result = -1
    closeFd(fd)
    fail("listen")

proc peerUid(fd: cint): cuint =
  var cred = UCred()
  var len = cuint(sizeof(UCred))
  if cGetSockOpt(fd, SolSocket, SoPeerCred, addr cred, addr len) != 0:
    fail("getsockopt peercred")
  result = cred.uid

proc acceptClient*(listener: cint; timeoutMs: int): cint =
  result = -1
  let revents = pollFd(listener, PollIn, timeoutMs)
  if revents == 0: return -1
  if (revents and (PollErr or PollHup)) != 0:
    fail("listener poll error")
  while true:
    var addrLen = SockaddrLen
    let fd = cAccept(listener, nil, addr addrLen)
    if fd >= 0:
      result = fd
      break
    let err = errnoVal()
    if err == Einter: continue
    if err == ErrnoEagain: return -1
    fail("accept")
  if peerUid(result) != cGetEuid():
    closeFd(result)
    result = -1
    raise newException(StreamError, "stream socket peer uid mismatch")

proc connectClient*(path: string): cint =
  let sockAddr = fillAddr(path)
  defer: freeAddr(sockAddr)
  result = cSocket(AfUnix, SockStream or SockNonblock or SockCloexec, 0)
  if result < 0: fail("create")
  if cConnect(result, cast[pointer](sockAddr), SockaddrLen) != 0:
    let fd = result
    result = -1
    closeFd(fd)
    fail("connect " & path)

proc sendAllBlocking*(fd: cint; data: openArray[byte]): bool =
  var sent = 0
  while sent < data.len:
    let n = cast[int](cSend(fd, unsafeAddr data[sent], csize_t(data.len - sent), MsgNoSignal))
    if n > 0:
      sent += n
      continue
    if n == 0: return false
    let err = errnoVal()
    if err == Einter: continue
    if err == ErrnoEagain:
      discard pollFd(fd, PollOut, 1000)
      continue
    if err == EconnReset or err == EPIPE: return false
    fail("send")
  result = true

proc trySend*(fd: cint; data: openArray[byte]; sent: var int): bool =
  if sent >= data.len: return true
  let n = cast[int](cSend(fd, unsafeAddr data[sent], csize_t(data.len - sent), MsgNoSignal))
  if n >= 0:
    sent += n
    return true
  let err = errnoVal()
  if err == ErrnoEagain or err == Einter: return true
  if err == EconnReset or err == EPIPE: return false
  fail("send")

proc tryRecv*(fd: cint; data: var seq[byte]): RecvResult =
  const Chunk = 65536
  let start = data.len
  data.setLenUninit(start + Chunk)
  let n = cast[int](cRecv(fd, addr data[start], Chunk.csize_t, 0))
  if n > 0:
    data.setLen(start + n)
    return RecvResult.Data
  data.setLen(start)
  if n == 0: return RecvResult.Eof
  let err = errnoVal()
  if err == ErrnoEagain or err == Einter: return RecvResult.Eagain
  if err == EconnReset: return RecvResult.Eof
  fail("recv")

proc tryRecv*(fd: cint; decoder: var FrameDecoder): RecvResult =
  tryRecv(fd, decoder.buf)

proc removeSocket*(path: string) =
  discard cUnlink(path.cstring)

proc cAccess(path: cstring; mode: cint): cint {.
  importc: "access", header: "<unistd.h>".}

proc socketExists*(path: string): bool =
  cAccess(path.cstring, 0) == 0
