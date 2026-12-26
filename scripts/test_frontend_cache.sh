#!/usr/bin/env sh
# Run after building the CLI in the repository root.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/kvist-frontend-cache.XXXXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
export KVIST_CACHE_DIR="$work/cache"
unset KVIST_NO_COMPILE_CACHE
main="$work/program/main.kvist"
lib="$work/program/lib/lib.kvist"
mkdir -p "$(dirname "$lib")"
cat > "$lib" <<'KVIST'
(package lib)
(defn demo [xs: []int] (let [view xs[:] :defer] (println (count view))))
(def answer 7)
KVIST
cat > "$main" <<'KVIST'
(package main)
(import lib "lib")
(defn main [] (println lib.answer))
KVIST

# An unused library declaration still produces the same diagnostic on
# a fresh translation, an exact graph hit and a package-only hit.
./kvist frontend-check "$main" 2>"$work/cold"
grep -Fq 'lib.kvist:2:35: warning[KVO006/' "$work/cold"
./kvist check "$main" --timings-json "$work/check.json" 2>"$work/check"
grep -Fq '"cache_status":"hit"' "$work/check.json"
cmp "$work/cold" "$work/check"
printf '\n;; another revision\n' >> "$main"
./kvist frontend-check "$main" --timings-json "$work/edit.json" 2>"$work/edit"
grep -Fq '"imports_reused":true' "$work/edit.json"
grep -Fq '"packages_reused":1' "$work/edit.json"
cmp "$work/cold" "$work/edit"

# Reading the graph for explicit output needs complete source maps. All
# comparisons use the same output path because generated imports are relative.
write_maps() {
    ./kvist compile "$main" --packages -o "$work/out/main.odin" --map "$work/out/main.map" \
        --timings-json "$work/compile.json" 2>"$work/compile"
    cmp "$work/cold" "$work/compile"
    grep -Fq "\"cache_status\":\"$1\"" "$work/compile.json"
}
mkdir "$work/out"
write_maps hit
mv "$work/out" "$work/cached"
mkdir "$work/out"
(export KVIST_NO_COMPILE_CACHE=1; write_maps disabled)
diff -ru "$work/cached" "$work/out"
mv "$work/out" "$work/fresh"
mkdir "$work/out"
for maps in "$KVIST_CACHE_DIR"/compile-packages/*/maps.json; do
    printf '{}' > "$maps"
done
write_maps miss
diff -ru "$work/fresh" "$work/out"
write_maps hit
diff -ru "$work/fresh" "$work/out"

# Clear just the current graph, leaving the earlier revision, reusable
# library and saved evaluation output in place.
printf saved > "$KVIST_CACHE_DIR/saved"
[ "$(./kvist cache inspect | wc -l | tr -d ' ')" = 2 ]
./kvist cache clear "$main"
[ "$(./kvist cache inspect | wc -l | tr -d ' ')" = 1 ]
./kvist frontend-check "$main" --timings-json "$work/reload.json" 2>"$work/reload"
grep -Fq '"packages_reused":2' "$work/reload.json"
cmp "$work/cold" "$work/reload"
./kvist cache clear
[ -z "$(./kvist cache inspect)" ]
[ ! -d "$KVIST_CACHE_DIR/package-frontend" ]
[ ! -d "$KVIST_CACHE_DIR/fingerprints" ]
[ "$(cat "$KVIST_CACHE_DIR/saved")" = saved ]

# A different root using the alias testing must not inject it into the
# cached kvist:test package, which uses its own t__testing alias.
./kvist compile examples/packages/testing.kvist --packages -o "$work/first.odin" --map "$work/first.map"
second=examples/coverage/packages/arr-package-tests.kvist
mkdir "$work/second"
./kvist compile "$second" --packages -o "$work/second/main.odin" --map "$work/second/main.map"
mv "$work/second" "$work/reused"
mkdir "$work/second"
KVIST_NO_COMPILE_CACHE=1 ./kvist compile "$second" --packages -o "$work/second/main.odin" --map "$work/second/main.map"
diff -ru "$work/reused" "$work/second"

# The entry file never imports core explicitly. Changing a built-in
# macro must invalidate even a plain program with no eager operations.
mkdir -p "$work/stdlib/core" "$work/plain"
export KVIST_ROOT="$work/stdlib"
plain="$work/plain/main.kvist"
printf '(package main)\n(defn main [] (println (number)))\n' > "$plain"
for n in 11 22; do
    printf '(package core)\n(defmacro number [] %s)\n(defmacro println [x] `(fmt.println ~x))\n' "$n" > "$work/stdlib/core/core.kvist"
    [ "$(./kvist run "$plain")" = "$n" ]
done
printf 'Shared frontend cache, diagnostics, source maps and clearing passed.\n'
