## OS file drag-and-drop results queued by guiPlugin (SDL DROP
## events are duplicated out of SDL temporary strings), drained on
## the UI thread via takeDroppedFiles. Mutex-guarded like
## fileDialogs.nim results; all entry points run on the UI thread.

import sdl3

type
  DroppedFile* = object
    path*: string
    x*, y*: float32
      ## Window coordinates of the last DROP_POSITION of this drag.

var
  dropMutex: SdlMutex
  droppedFiles: seq[DroppedFile]

proc ensureDropMutex() =
  if dropMutex.isNil:
    dropMutex = createMutex()

proc queueDroppedFile*(path: string; x, y: float32) =
  ensureDropMutex()
  lockMutex(dropMutex)
  droppedFiles.add DroppedFile(path: path, x: x, y: y)
  unlockMutex(dropMutex)

proc takeDroppedFiles*(): seq[DroppedFile] {.raises: [].} =
  ## Oldest drop first; drains the queue.
  ensureDropMutex()
  lockMutex(dropMutex)
  result = droppedFiles
  droppedFiles = @[]
  unlockMutex(dropMutex)

proc pendingDroppedFiles*(): int {.raises: [].} =
  ensureDropMutex()
  lockMutex(dropMutex)
  result = droppedFiles.len
  unlockMutex(dropMutex)
