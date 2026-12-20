import std/heapqueue

type
  Deadline* = object
    due*: int64
    slot*: int
    stamp*: uint32
    animation*: bool

  Schedule* = object
    heap: HeapQueue[Deadline]

func `<`*(a, b: Deadline): bool =
  a.due < b.due or (a.due == b.due and a.slot < b.slot)

proc add*(schedule: var Schedule; due: int64; slot: int; stamp: uint32;
          animation = false) =
  schedule.heap.push Deadline(due: due, slot: slot, stamp: stamp, animation: animation)

func len*(schedule: Schedule): int = schedule.heap.len

func peek*(schedule: Schedule): Deadline = schedule.heap[0]

proc pop*(schedule: var Schedule): Deadline = schedule.heap.pop()

proc compact*(schedule: var Schedule; live: proc(deadline: Deadline): bool) =
  var kept: HeapQueue[Deadline]
  while schedule.heap.len > 0:
    let deadline = schedule.heap.pop()
    if live(deadline): kept.push deadline
  schedule.heap = kept
