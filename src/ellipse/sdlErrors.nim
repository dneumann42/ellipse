import sdl3

type SDLError* = object of CatchableError

proc failSDL*(operation: string) {.noreturn, raises: [SDLError].} =
  raise newException(SDLError, operation & ": " & $getError())
