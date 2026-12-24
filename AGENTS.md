# Ellipse style & code guide

## Formatting

Format everything with nph: `nimble format` runs nph over every
`.nim` file in the repo. Don't hand-tune formatting against it.

## Naming

- Types, enum members, constants: PascalCase. No prefixes, no
  postfixes. Nim overloads enum members (and other symbols) by type,
  so `Push`/`Pop`, `Top`/`Bottom`, `None` can live in different
  enums at once. Never invent a prefix (`mk`, `fd`, `pk`, `os`,
  Hungarian-style) to disambiguate declarations. Qualify
  `Type.Member` only where a bare name is ambiguous at a use site —
  qualify the use, don't rename the member.
- Constants are PascalCase too (`MaxPayload`, `PreviewEmptySize`).
  No magic numbers inline where a named constant belongs.

## Sum types vs enums

- Variants carry different fields per kind → Nim 2.4 anonymous-case
  sum type (unnamed `case`; destructure bindings in branches,
  variant constructors to construct).
- Every variant has the same fields → plain enum + flat fields. A
  bool/uint8 tag is correct there; don't fake a sum type.
- Constructors: value types `Type.init(...)`, ref types
  `Type.new(...)`, called as `Type.init()`, not `init(Type())`.

## Code rules

- No `discard` on unused parameters, no redundant `return result`,
  no unused parameters. Parameters are immutable by default; `var`
  binds the caller's storage directly — use `var`, not `ptr`.
- No copies in/out across plugin dispatch (see below).

## Plugin state (plugnim)

- `applicationStates:` in applications.nim declares the app's state
  vars. Those vars are the sole storage for that state; plugins hold
  no copies of it.
- A plugin hook declares exactly the state it needs as parameters.
  Generated dispatch passes the applicationStates vars by name;
  `var` parameters bind that storage directly — no
  copy-in/write-back protocol, no registration, no allocation.
- `dt`/`frameDt` are `let {.inject.}` rebuilt every loop
  iteration (fixed `dt` from `config.fixedDt` when set, else
  clamped frame time). Read-only inputs, not state: never declare
  them as state, never `var`-bind them — no plugin can rewrite
  another plugin's timestep.
- Ordering within a hook comes from `{.order: ...}` pragmas and
  defineOrder handles (orders.nim), never from registration calls.

## ECS

- Zero registration: component identity is a deterministic
  compile-time key interned at runtime. Never assign component ids
  manually; serialize by type name.
- Iterate views directly: `for e in ecs.view(A, B): ...` (any
  arity, destructure). No `forEach`-style helpers in public API.
  `require`/`exclude` preserve the wrapper.

## Input & loop

- Ellipse owns application action input. Clients define their own
  action enums and query them live (`Jump.pressed`, edges persist
  a few frames in Ellipse). No input-snapshot layer in apps.
- The app loop and fixed-step tick are Ellipse's
  (applications.nim); scenes and plugins hook into them, they don't
  run their own loops.
