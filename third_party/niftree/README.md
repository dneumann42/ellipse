# Vendored niftree

Vendored copy of `src/` from the sibling niftree checkout (MIT, per
`../niftree/niftree.nimble`), so ellipse builds standalone — e.g. in CI —
without the sibling checkout. `config.nims` prefers `../niftree/src` when
present and falls back to this copy. Refresh by re-copying `src/` from the
niftree repo.
