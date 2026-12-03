#!/usr/bin/env bash
# Populate docs/ with symlinks to every markdown file in the repository (plus the images they
# embed and every rendered architecture diagram), so mkdocs.yml can point docs_dir at a normal
# subdirectory while the documentation keeps living next to the code it describes. docs/ is
# gitignored and regenerated here — by the Pages CI job, or locally before `mkdocs serve` /
# `mkdocs build` — so it never goes stale relative to the actual doc set.
#
# Works with BSD and GNU find/ln (macOS and Linux).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

link() {   # link <repo-relative path>
  local rel=$1 dest="docs/$1" target
  [ -e "$rel" ] || return 0
  mkdir -p "$(dirname "$dest")"
  target=$(python3 -c "import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))" "$rel" "$(dirname "$dest")")
  ln -sfn "$target" "$dest"
}

rm -rf docs
mkdir -p docs

# Every markdown file, excluding tooling, runtime and build directories
find . \( -name .venv -o -name node_modules -o -name .git -o -name __pycache__ -o -path ./docs \
          -o -path ./site -o -path ./public -o -path ./app -o -path './components/*/.venv' \
          -o -path ./components/_template \) -prune \
       -o -type f -name '*.md' -print | sed 's#^\./##' |
while read -r f; do link "$f"; done

# Rendered diagrams
find arch components -type f \( -name '*.png' -o -name '*.svg' \) 2>/dev/null | sed 's#^\./##' |
while read -r f; do link "$f"; done

# Any other FILE a markdown page links to relatively (images, env files, q sources ...), resolved
# relative to that page, so the site can serve it and strict mode sees no broken link
find . \( -name .git -o -name node_modules -o -name .venv -o -path ./docs -o -path ./site -o -path ./public -o -path ./app -o -path ./components/_template \) -prune \
       -o -type f -name '*.md' -print | sed 's#^\./##' |
while read -r md; do
  { grep -oE '\]\(([^)#?]+)(#[^)]*)?\)' "$md" 2>/dev/null || true; } | sed -E 's/^\]\(([^)#?]+).*\)$/\1/' |
  while read -r ref; do
    case "$ref" in http*|mailto*|/*|*.md) continue ;; esac
    rel=$(python3 -c "import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))" "$md" "$ref")
    if [ -f "$rel" ]; then link "$rel"; fi
  done
done

# The Stack Visualizer (viz/README.md): docs/viz/ is the built app (viz/dist, built here when npm is on PATH and dist is
# missing or older than its sources) with, under docs/viz/stacks/, index.json and each root stack's committed
# snapshot (stacks/<stack>/stack.json, or refusal.json for a stack the resolver refuses, and schemas.json, the tables
# its simulation moves), so the cards' links (../viz/index.html?stack=<stack>) and CATALOG.md's resolve in the site;
# docs/viz/start.json (stacks/start.json) is what the read-only start page at docs/viz/ lists. The snapshots carry no
# sources.json and no deployment views; the app shows its code panel and deployment tabs as unavailable. Without npm and a built dist
# the pages are skipped with a warning and the links are dead.
viz_stale() {
  [ -f viz/dist/index.html ] || return 0
  [ -n "$(find viz/src viz/index.html viz/package.json viz/package-lock.json viz/vite.config.ts viz/tsconfig.json -newer viz/dist/index.html -print -quit 2>/dev/null)" ]
}
if viz_stale && command -v npm >/dev/null 2>&1; then
  { [ -d viz/node_modules ] || npm --prefix viz ci --no-audit --no-fund; } && npm --prefix viz run build >&2 \
    || echo "gen-docs-symlinks: the Stack Visualizer build failed" >&2
fi
if [ -f viz/dist/index.html ]; then
  viz_stale && echo "gen-docs-symlinks: warning: viz/dist is older than viz/src and npm is not available; using it" >&2
  # viz/README.md was linked above as docs/viz/README.md, which mkdocs would build to viz/index.html over the app's
  rm -f docs/viz/README.md; mkdir -p docs/viz && cp -R viz/dist/. docs/viz/ && rm -rf docs/viz/stacks && mkdir -p docs/viz/stacks
  RA_HOME=$PWD . tests/resolver/stacks.sh
  list=""
  for s in $STACKS; do
    for f in stack.json refusal.json schemas.json; do
      if [ -f "stacks/$s/$f" ]; then mkdir -p "docs/viz/stacks/$s"; cp "stacks/$s/$f" "docs/viz/stacks/$s/$f"; fi
    done
    if [ -d "docs/viz/stacks/$s" ]; then list="$list${list:+,}\"$s\""; fi
  done
  echo "[$list]" > docs/viz/stacks/index.json
  rm -f docs/viz/start.json; [ -f stacks/start.json ] && cp stacks/start.json docs/viz/start.json
else
  echo "gen-docs-symlinks: warning: no Stack Visualizer in docs/ (npm is not available and viz/dist is not built)" >&2
fi

echo "docs/ regenerated: $(find docs -type l | wc -l | tr -d ' ') symlinks"
