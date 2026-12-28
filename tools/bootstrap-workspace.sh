#!/bin/sh
# Bootstrap a fresh Ellipse workspace: clone sibling dependencies at
# their pinned revisions beside this ellipse checkout and install
# Nim dependencies. See DEPENDENCIES.md for the full manifest.
#
# Usage: sh tools/bootstrap-workspace.sh [workspace-dir]
#   workspace-dir defaults to the parent of this ellipse checkout
#   (the Workspace2 layout: ellipse/, plugnim/, nifkit/ side by side).
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ws=${1:-$(dirname "$root")}

PLUGNIM_PIN=v0.2.0
NIFKIT_PIN=415e5bd429f25b0510782f9245bd9c89168efd28

clone_at() {
  # clone_at <url> <dest> <pin>
  if [ -d "$ws/$2/.git" ]; then
    cur=$(git -C "$ws/$2" rev-parse --short HEAD)
    echo "$2: present at $cur (pin: $3) -- left untouched"
  else
    git clone --quiet "$1" "$ws/$2"
    git -C "$ws/$2" checkout --quiet "$3"
    echo "$2: cloned at $3"
  fi
}

echo "Workspace: $ws"
echo "Ellipse:   $(git -C "$root" rev-parse --short HEAD) (tag: $(git -C "$root" describe --tags --exact-match 2>/dev/null || echo none))"
clone_at https://github.com/dneumann42/plugnim.git  plugnim "$PLUGNIM_PIN"
clone_at https://github.com/dneumann42/nifkit.git   nifkit  "$NIFKIT_PIN"

export PATH="$HOME/.nimble/bin:$PATH"
echo "Installing Nim dependencies for plugnim and ellipse..."
(cd "$ws/plugnim" && nimble install -d -y >/dev/null && echo "plugnim: ok")
(cd "$root" && nimble install -d -y >/dev/null && echo "ellipse: ok")

echo
echo "Next: nimble waylandRuntime (first build), then copy/clone each app"
echo "beside ellipse (all pin ellipse v0.2.0 / plugnim v0.2.0):"
echo "  alatar_bar gothivania Koral ellwm duck monitors"
echo "  anima banana pazuzu smoke scratch todos"
echo "Note: alatar_bar, Koral, duck, smoke have no GitHub remote yet and"
echo "anima/banana/pazuzu/scratch/todos/ellwm are not git repos -- copy"
echo "those directories over manually (see DEPENDENCIES.md)."