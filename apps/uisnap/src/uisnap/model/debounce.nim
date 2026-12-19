## Coalesce edits by key until the whole batch has been idle.

import std/tables

type Debounce*[K, V] = object
  changes: OrderedTable[K, tuple[original, latest: V]]
  deadline*: int64

proc record*[K, V](batch: var Debounce[K, V]; key: K; before, after: V;
                   now, delay: int64) =
  if before == after:
    return
  let original = batch.changes.getOrDefault(key, (before, before)).original
  batch.changes.del(key)
  if original != after:
    batch.changes[key] = (original, after)
  batch.deadline = if batch.changes.len > 0: now + delay else: 0

proc take*[K, V](batch: var Debounce[K, V]): seq[tuple[key: K, value: V]] =
  for key, change in batch.changes:
    result.add (key, change.latest)
  batch.changes.clear()
  batch.deadline = 0
