## SDL dialogs are async, callback may run on another thread: results
## are mutex-queued, collected on the caller's thread via
## takeFileDialogResult. A synthetic EVENT_USER wakes a blocked loop.

import std/[options, strutils, tables]
import sdl3
import ./sdlErrors

export sdlErrors

type
  FileFilter* = object
    name*: string
    pattern*: string
      ## ;-separated exts without dots, or "*" for all files.

  FileDialogKind* = enum
    fdOpenFile, fdSaveFile, fdOpenFolder

  FileDialogOutcome* = enum
    fdPicked, fdCancelled, fdFailed

  FileDialogResult* = object
    kind*: FileDialogKind
    outcome*: FileDialogOutcome
    paths*: seq[string]
      ## Chosen paths; empty unless outcome == fdPicked.
    filter*: int
      ## Index of the filter the user picked, or -1 when unknown.
    message*: string
      ## Failure detail; empty unless outcome == fdFailed.

  DialogRequest = ref object
    kind: FileDialogKind
    filters: seq[FileFilter]
    sdlFilters: seq[sdl3.DialogFileFilter]
    location: string

var
  dialogMutex: SdlMutex
  activeDialogs: Table[pointer, DialogRequest]
  dialogResults: seq[FileDialogResult]

proc fileFilter*(name: string; extensions: openArray[string]): FileFilter {.
    raises: [SDLError].} =
  if name.len == 0:
    raise newException(SDLError, "file filter name must not be empty")
  if extensions.len == 0:
    raise newException(SDLError,
      "file filter '" & name & "' has no extensions")
  var parts: seq[string]
  for ext in extensions:
    var e = ext
    while e.startsWith("."):
      e = e[1 .. ^1]
    if e == "*":
      if extensions.len > 1:
        raise newException(SDLError,
          "file filter '" & name & "': '*' cannot be mixed with extensions")
      return FileFilter(name: name, pattern: "*")
    if e.len == 0:
      raise newException(SDLError,
        "file filter '" & name & "' has an empty extension")
    for c in e:
      if c notin {'a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.'}:
        raise newException(SDLError,
          "file filter '" & name & "': invalid character '" & c &
            "' in extension '" & ext & "'")
    parts.add(e)
  FileFilter(name: name, pattern: parts.join(";"))

proc ensureDialogMutex() =
  if dialogMutex.isNil:
    dialogMutex = createMutex()

proc fileDialogCallback(userdata: pointer; filelist: cstringArray;
                        filter: cint) {.cdecl.} =
  ## SDL thread: copy everything needed before returning, then queue + wake.
  ensureDialogMutex()
  lockMutex(dialogMutex)
  if userdata in activeDialogs:
    var result = FileDialogResult(kind: activeDialogs[userdata].kind,
                                  filter: int(filter))
    if filelist.isNil:
      result.outcome = fdFailed
      result.message = $getError()
      if result.message.len == 0:
        result.message = "file dialog failed"
    elif filelist[0].isNil:
      result.outcome = fdCancelled
    else:
      var i = 0
      while not filelist[i].isNil:
        result.paths.add($filelist[i])
        inc i
      result.outcome = fdPicked
    activeDialogs.del(userdata)
    dialogResults.add(result)
  unlockMutex(dialogMutex)
  var wake: Event
  wake.type = EVENT_USER
  wake.user.code = 0
  discard pushEvent(wake)

proc showDialog(window: Window; kind: FileDialogKind;
                filters: openArray[FileFilter]; defaultLocation: string;
                allowMany: bool; operation: string): bool {.raises: [SDLError].} =
  if window.isNil:
    raise newException(SDLError, operation & " requires a window")
  when defined(linux):
    discard setHintWithPriority(HINT_FILE_DIALOG_DRIVER, "portal", HINT_OVERRIDE)
  ensureDialogMutex()
  let request = DialogRequest(kind: kind, filters: @filters,
                              location: defaultLocation)
  request.sdlFilters = newSeq[sdl3.DialogFileFilter](request.filters.len)
  for i, filter in request.filters:
    request.sdlFilters[i] = sdl3.DialogFileFilter(
      name: filter.name.cstring, pattern: filter.pattern.cstring)
  let userdata = cast[pointer](addr request[])
  lockMutex(dialogMutex)
  activeDialogs[userdata] = request
  unlockMutex(dialogMutex)
  let location = if request.location.len > 0: request.location.cstring
                 else: nil
  case kind
  of fdOpenFile:
    sdl3.showOpenFileDialog(fileDialogCallback, userdata, window,
                            request.sdlFilters, location, allowMany)
  of fdSaveFile:
    sdl3.showSaveFileDialog(fileDialogCallback, userdata, window,
                            request.sdlFilters, location)
  of fdOpenFolder:
    sdl3.showOpenFolderDialog(fileDialogCallback, userdata, window,
                              location, allowMany)
  true

proc openFileDialog*(window: Window;
                     filters: openArray[FileFilter] = [];
                     defaultLocation = ""; allowMany = false): bool {.
    discardable, raises: [SDLError].} =
  showDialog(window, fdOpenFile, filters, defaultLocation, allowMany,
             "openFileDialog")

proc saveFileDialog*(window: Window;
                     filters: openArray[FileFilter] = [];
                     defaultLocation = ""): bool {.
    discardable, raises: [SDLError].} =
  showDialog(window, fdSaveFile, filters, defaultLocation, false,
             "saveFileDialog")

proc openFolderDialog*(window: Window; defaultLocation = "";
                       allowMany = false): bool {.
    discardable, raises: [SDLError].} =
  showDialog(window, fdOpenFolder, [], defaultLocation, allowMany,
             "openFolderDialog")

proc takeFileDialogResult*(): Option[FileDialogResult] {.raises: [].} =
  ## Oldest finished result first; call until none.
  ensureDialogMutex()
  lockMutex(dialogMutex)
  if dialogResults.len > 0:
    result = some(dialogResults[0])
    dialogResults.delete(0)
  unlockMutex(dialogMutex)

proc pendingFileDialogs*(): int {.raises: [].} =
  ensureDialogMutex()
  lockMutex(dialogMutex)
  result = activeDialogs.len
  unlockMutex(dialogMutex)
