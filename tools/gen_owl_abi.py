#!/usr/bin/env python3
"""Generate third_party/ellipse_owl.h and src/owl/ellipseRaw.owl from the
{.exportc.} procs in src/ellipse/owl/abi/*.nim. The Nim signatures are
the source of truth and both artifacts are committed (regen: nimble
owlGen); the C contract test links the built lib against the header,
so drift between the three fails loudly.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# Order determines declaration order in the generated artifacts.
ABI_FILES = [
    "app.nim",
    "containers.nim",
    "builders.nim",
    "events.nim",
    "widgets.nim",
    "dialogs.nim",
    "draw.nim",
]
ABI_DIR = ROOT / "src/ellipse/owl/abi"
HEADER = ROOT / "third_party/ellipse_owl.h"
RAW = ROOT / "src/owl" / "ellipseRaw.owl"

C_TYPE = {
    "pointer": "void *",
    "cstring": "const char *",
    "cint": "int32_t",
    "cfloat": "float",
    "cdouble": "double",
    "int64": "int64_t",
    "uint32": "uint32_t",
    "uint64": "uint64_t",
}

OWL_ARG = {
    "pointer": "ptr",
    "cstring": "cstr",
    "cint": "int",
    "cfloat": "float",
    "cdouble": "double",
    "int64": "long",
    "uint32": "uint",
    "uint64": "size",
}

OWL_RET = dict(OWL_ARG)
OWL_RET["cstring"] = "text"


def kebab(name: str) -> str:
    out = []
    for ch in name:
        if ch.isupper():
            out.append("-")
            out.append(ch.lower())
        elif ch == "_":
            out.append("-")
        else:
            out.append(ch)
    return "".join(out).lstrip("-")


def parse_procs(src: str):
    procs = []
    pattern = re.compile(
        r"proc\s+(ellipse_\w+)\*\((.*?)\)\s*(?::\s*(\w+))?\s*\{[^}]*exportc[^}]*\}",
        re.S,
    )
    for m in pattern.finditer(src):
        name, params_raw, ret = m.group(1), m.group(2), m.group(3)
        params = []
        for chunk in params_raw.replace("\n", " ").split(";"):
            chunk = chunk.strip()
            if not chunk:
                continue
            pname, _, ptype = chunk.partition(":")
            params.append((pname.strip(), ptype.strip()))
        procs.append((name, params, ret))
    return procs


def main() -> int:
    procs = []
    for name in ABI_FILES:
        path = ABI_DIR / name
        if not path.is_file():
            print(f"missing ABI source {path}", file=sys.stderr)
            return 1
        procs += parse_procs(path.read_text())
    if not procs:
        print("no exportc procs found", file=sys.stderr)
        return 1
    seen = set()
    for name, params, ret in procs:
        if name in seen:
            print(f"duplicate proc {name}", file=sys.stderr)
            return 1
        seen.add(name)
        for _, t in params + ([(None, ret)] if ret else []):
            if t not in C_TYPE:
                print(f"{name}: unmapped type {t!r}", file=sys.stderr)
                return 1

    lines = [
        "#pragma once",
        "",
        "/* Ellipse C ABI for Owl programs. Generated from",
        " * the .nim files under src/ellipse/owl/abi/ by tools/gen_owl_abi.py - do not edit.",
        " *",
        " * Rules: opaque void* handles, scalars and C strings only, no",
        " * callbacks. Node handles are valid until ellipse_app_present.",
        " * Widget calls are only valid between ellipse_app_poll and",
        " * ellipse_app_present on the caller's thread. Failures return",
        " * 0/nil and set the message from ellipse_last_error. */",
        "",
        "#include <stdint.h>",
        "",
        "#ifdef __cplusplus",
        'extern "C" {',
        "#endif",
        "",
    ]
    for name, params, ret in procs:
        cret = C_TYPE[ret] if ret else "void"
        if params:
            cparams = ", ".join(f"{C_TYPE[t]} {p}" for p, t in params)
        else:
            cparams = "void"
        lines.append(f"{cret} {name}({cparams});")
    lines += ["", "#ifdef __cplusplus", "}", "#endif", ""]
    HEADER.parent.mkdir(parents=True, exist_ok=True)
    HEADER.write_text("\n".join(lines))

    raw = [
        "; Ellipse raw bindings for Owl. GENERATED from ellipse/src/ellipse/owl/abi/*.nim",
        "; by ellipse/tools/gen_owl_abi.py - do not edit by hand.",
        ";",
        "; App code should use ellipse.Ellipse (src/owl/ellipse.owl), not these names",
        "; directly. All ellipse_* functions take the app handle first",
        "; (except the app-less helpers noted in ellipse.owl).",
        "",
        'native-library "ellipse_owl"',
        "",
        "export [",
    ]
    raw += ["    " + kebab(name) for name, _, _ in procs]
    raw += ["]", ""]
    for name, params, ret in procs:
        owl_params = " ".join(f"{kebab(p)} {OWL_ARG[t]}" for p, t in params)
        owl_ret = OWL_RET[ret] if ret else "none"
        raw.append(
            f'bind {kebab(name)} ["libellipse_owl.so" "{name}"] ({owl_params}) -> {owl_ret}'
        )
    raw.append("")
    RAW.write_text("\n".join(raw))
    print(f"wrote {HEADER} and {RAW} ({len(procs)} procs)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
