# {{TITLE}}

A 3D scene on the ellipse engine: a spinning cube over a floor, drawn with
`Artist3D` (modeled on `examples/hello3d.nim` in the ellipse checkout).

## Run it

    nim c -r src/main.nim

The `config.nims` file points the compiler at the ellipse checkout. Edit the
paths there if you keep ellipse somewhere else.

## Shaders

The engine's shaders are built once in the ellipse checkout:

    cd <ellipse checkout> && make shaders

They are read at compile time of the engine modules, so the checkout needs
them built before this project's first build.

## Next steps

- `documentation/worlds.md` in the ellipse checkout: worlds, terrain, more.
- `examples/hello3d.nim` and `examples/terrain_editor.nim` for fuller scenes.
