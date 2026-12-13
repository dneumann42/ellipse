## Native file dialogs, wrapping SDL3's dialog API
## (SDL_ShowOpenFileDialog and friends).
##
## SDL dialogs are asynchronous, and their callback may run on a
## different thread than the caller. The results are therefore queued
## here, behind a mutex, and collected on the caller's own thread --
## in a GUI app, typically once per frame:
##
## .. code-block:: nim
##   if openFileDialog(window, [fileFilter("World", ["nif"])]):
##     discard  # dialog launched; the result arrives later
##   # ... later, on the main thread:
##   let result = takeFileDialogResult()
##   if result.isSome and result.get.outcome == fdPicked:
##     echo result.get.paths[0]
##
## When a result lands, a synthetic EVENT_USER event is pushed so an
## event loop blocked waiting for input wakes up and can collect it.

import std/[options, strutils, tables]
import sdl3
import ./sdlErrors

export sdlErrors

type
  FileFilter* = object
    ## One entry in a dialog's filter dropdown.
    name*: string
      ## User-readable label, e.g. "World".
    pattern*: string
      ## Extensions the filter accepts, ;-separated and without dots
      ## ("nif", "nif;world"), or "*" for all files.

  FileDialogKind* = enum
    fdOpenFile, fdSaveFile, fdOpenFolder

  FileDialogOutcome* = enum
    fdPicked, fdCancelled, fdFailed

  FileDialogResult* = object
    ## The outcome of one finished file dialog.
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
  ## Build a filter from bare extensions: ["nif"] becomes pattern
  ## "nif", [".nif", "world"] becomes "nif;world", and ["*"]
  ## accepts every file. Raises SDLError on an empty name, an empty
  ## extension list, or an extension SDL would reject.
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
  ## Runs on SDL's thread. Copies everything it needs out of the
  ## callback arguments before returning, queues the result, and
  ## nudges the event loop awake.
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
  ## Ask the user to pick one or more existing files, optionally
  ## filtered. defaultLocation is the folder (or file) the dialog
  ## starts from. Returns true once the dialog is showing; collect
  ## the choice later with takeFileDialogResult.
  showDialog(window, fdOpenFile, filters, defaultLocation, allowMany,
             "openFileDialog")

proc saveFileDialog*(window: Window;
                     filters: openArray[FileFilter] = [];
                     defaultLocation = ""): bool {.
    discardable, raises: [SDLError].} =
  ## Ask the user to pick a new or existing file to write, prefilled
  ## from defaultLocation when given.
  showDialog(window, fdSaveFile, filters, defaultLocation, false,
             "saveFileDialog")

proc openFolderDialog*(window: Window; defaultLocation = "";
                       allowMany = false): bool {.
    discardable, raises: [SDLError].} =
  ## Ask the user to pick one or more existing folders.
  showDialog(window, fdOpenFolder, [], defaultLocation, allowMany,
             "openFolderDialog")

proc takeFileDialogResult*(): Option[FileDialogResult] {.raises: [].} =
  ## The oldest finished dialog's result, if any. Results arrive in
  ## the order their dialogs finished; call until this returns none.
  ensureDialogMutex()
  lockMutex(dialogMutex)
  if dialogResults.len > 0:
    result = some(dialogResults[0])
    dialogResults.delete(0)
  unlockMutex(dialogMutex)

proc pendingFileDialogs*(): int {.raises: [].} =
  ## How many launched dialogs have not reported back yet.
  ensureDialogMutex()
  lockMutex(dialogMutex)
  result = activeDialogs.len
  unlockMutex(dialogMutex)