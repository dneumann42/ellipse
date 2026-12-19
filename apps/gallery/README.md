# gallery

A pure Nim ellipse application.

## Run

```sh
nimble run
```

## Build

```sh
nim c -d:release -o:bin/gallery src/gallery.nim
./bin/gallery
```

## Hotload

Watch the sources and open the app in the streaming dumb client; saving a
file rebuilds it and reloads it in place (needs the sibling ../ellipse
checkout for the dumb client sources):

```sh
nimble hotload
```
