import std/macros

type
  Opt*[T] = object
    case
    of None:
      discard
    of Some:
      value*: T

type OptAccessError* = object of CatchableError

func isSome*[T](opt: Opt[T]): bool {.raises: [].} =
  case opt
  of None: false
  of Some: true

func isNone*[T](opt: Opt[T]): bool {.raises: [].} =
  not opt.isSome

proc get*[T](opt: Opt[T]): T {.raises: [OptAccessError].} =
  case opt
  of None: raise OptAccessError.newException("Cannot get a value from None")
  of Some(value): value

proc get*[T](opt: var Opt[T]): var T {.raises: [OptAccessError].} =
  case opt
  of None: raise OptAccessError.newException("Cannot get a value from None")
  of Some(value): return value

func get*[T](opt: Opt[T], fallback: T): T {.raises: [].} =
  case opt
  of None: fallback
  of Some(value): value

proc map*[T, U](opt: Opt[T], transform: proc (value: T): U): Opt[U]
    {.raises: [], effectsOf: transform.} =
  case opt
  of None: None()
  of Some(value): Some(value: transform(value))

proc flatMap*[T, U](opt: Opt[T], transform: proc (value: T): Opt[U]): Opt[U]
    {.raises: [], effectsOf: transform.} =
  case opt
  of None: None()
  of Some(value): transform(value)

func flatten*[T](opt: Opt[Opt[T]]): Opt[T] {.raises: [].} =
  case opt
  of None: None()
  of Some(value): value

proc filter*[T](opt: sink Opt[T], predicate: proc (value: T): bool): Opt[T]
    {.raises: [], effectsOf: predicate.} =
  case opt
  of None: discard
  of Some(value):
    if predicate(value):
      result = move(opt)

proc ifSome*[T](opt: Opt[T], action: proc (value: T))
    {.raises: [], effectsOf: action.} =
  case opt
  of None: discard
  of Some(value): action(value)

func `==`*[T](left, right: Opt[T]): bool =
  case left
  of None: right.isNone
  of Some(leftValue):
    case right
    of None: false
    of Some(rightValue): leftValue == rightValue

macro `??`*[T](opt: Opt[T], fallback: untyped): untyped =
  let value = genSym(nskTemplate, "value")
  result = quote do:
    case `opt`
    of None: `fallback`
    of Some(`value`): `value`

macro `?`*[T](opt: Opt[T]): untyped =
  let value = genSym(nskTemplate, "value")
  result = quote do:
    case `opt`
    of None: return None()
    of Some(`value`): `value`
