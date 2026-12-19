#!/bin/sh
# End-to-end checks for ellipse.Ellipse against libellipse_owl: the counter
# example built with --no-eval (clang/LLD link, no LLVM in the binary)
# and run under both the JIT (-r) and as a compiled binary.
# usage: sh tests/owl/owl_cli_test.sh /path/to/owl [ellipse-lib-dir]
# Requires the Owl modules installed (nimble owlInstall, or src/owl/ linked
# into ~/.local/owl/ellipse). Skips (exit 0) when libellipse_owl.so is
# not found.
set -eu
owl=$1
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/../.." && pwd)
libdir=${2:-${ELLIPSE_OWL_LIBDIR:-$root/bin}}
if [ ! -f "$libdir/libellipse_owl.so" ]; then
    echo "owl_cli_test: no libellipse_owl.so in $libdir (skipping)"
    exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export LIBRARY_PATH=$libdir${LIBRARY_PATH:+:$LIBRARY_PATH}
export LD_LIBRARY_PATH=$libdir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}

# The gallery must at least compile (emit IR) in --no-eval mode.
"$owl" --no-eval --emit-ir "$work/gallery.ll" "$root/src/owl/examples/ellipse-gallery.owl"
grep -q '^; owl native-library: ellipse_owl' "$work/gallery.ll"

# Compiled mode: clang/LLD links -lellipse_owl; no LLVM libraries may
# leak into the --no-eval binary.
"$owl" --build --no-eval "$root/src/owl/examples/ellipse-counter.owl" -o "$work/counter"
ldd "$work/counter" | grep -q 'libellipse_owl.so'
if ldd "$work/counter" | grep -qi 'llvm'; then
    echo "owl_cli_test: LLVM leaked into --no-eval binary" >&2
    exit 1
fi

# Both modes must enter the Ellipse event loop and stay there (a
# timeout kill, exit 124, means the window loop ran without crashing).
run_expect_loop() {
    desc=$1; shift
    if command -v weston >/dev/null 2>&1; then
        set +e
        timeout 12 sh "$root/tests/withWayland.sh" "$@" >/dev/null 2>&1
        rc=$?
        set -e
    else
        echo "owl_cli_test: no Weston, skipping $desc run"
        return 0
    fi
    if [ "$rc" -ne 124 ]; then
        echo "owl_cli_test: $desc did not stay in its loop (exit $rc)" >&2
        exit 1
    fi
    echo "owl_cli_test: $desc ok"
}

run_expect_loop "compiled counter" "$work/counter"
run_expect_loop "JIT counter" "$owl" -r "$root/src/owl/examples/ellipse-counter.owl"
echo "owl CLI tests passed"