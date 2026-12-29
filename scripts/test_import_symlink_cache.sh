#!/usr/bin/env sh
# Run after building the CLI in the repository root.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/kvist-import-symlinks.XXXXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
unset KVIST_NO_COMPILE_CACHE

# The entry and adapter reach the same nominal type through different
# spellings. The entry path can be bare or include a directory.
cli="$PWD/kvist"
mkdir -p "$work/probe/model" "$work/probe/adapter"
cat > "$work/probe/model/value.kvist" <<'KVIST'
(package model)
(defstruct Value [x: int])
KVIST
cat > "$work/probe/adapter/wrap.kvist" <<'KVIST'
(package adapter)
(import m "../model")
(defn read [v: m.Value] -> int v.x)
KVIST
cat > "$work/probe/main.kvist" <<'KVIST'
(package main)
(import a "./adapter")
(import m "./model")
(defn main [] (println (a.read (m.Value 7))))
KVIST
check_identity() (
    cd "$1"
    export KVIST_CACHE_DIR="$work/cache-$3"
    "$cli" compile "$2" -o "$work/$3.odin"
    for status in miss hit; do
        "$cli" compile "$2" --packages -o "$work/out/main.odin" --timings-json "$work/timing.json"
        grep -Fq "\"cache_status\":\"$status\"" "$work/timing.json"
    done
    actual=$("$cli" run "$2")
    test "$actual" = 7
)
check_identity "$work" probe/main.kvist parent
check_identity "$work/probe" main.kvist local
cmp "$work/parent.odin" "$work/local.odin"

compile() {
    rm -rf "$work/out"
    ./kvist compile "$main" --packages -o "$work/out/main.odin" --map "$work/out/main.map" \
        --timings-json "$work/timing.json"
}

check_swap() {
    # The canonical files, their contents and their parent directories
    # stay unchanged. Only the mapping from import names to targets changes.
    rm "$libs/a" "$libs/b"
    ln -s "$1" "$libs/a"
    ln -s "$2" "$libs/b"
    check_changed_graph
}

check_changed_graph() {
    compile
    grep -Fq '"cache_status":"miss"' "$work/timing.json"
    grep -Fq '"imports_reused":false' "$work/timing.json"
    mv "$work/out" "$work/warm"
    KVIST_NO_COMPILE_CACHE=1 compile
    grep -Fq '"cache_status":"disabled"' "$work/timing.json"
    diff -ru "$work/warm" "$work/out"
    rm -rf "$work/warm"
    compile
    grep -Fq '"cache_status":"hit"' "$work/timing.json"
}

for mode in direct transitive; do
    export KVIST_CACHE_DIR="$work/cache-$mode"
    src="$work/$mode"
    main="$src/main.kvist"
    importer="$src"
    if [ "$mode" = transitive ]; then importer="$src/middle"; fi
    libs="$importer/libs"
    mkdir -p "$libs/first" "$libs/last"
    printf '(package first)\n(defn num [] -> int 1)\n' > "$libs/first/lib.kvist"
    printf '(package last)\n(defn num [] -> int 2)\n' > "$libs/last/lib.kvist"
    ln -s first "$libs/a"
    ln -s last "$libs/b"
    if [ "$mode" = direct ]; then
        cat > "$main" <<'KVIST'
(package main)
(import a "libs/a")
(import b "libs/b")
(defn main [] (println (a.num) (b.num)))
KVIST
    else
        cat > "$importer/middle.kvist" <<'KVIST'
(package middle)
(import a "libs/a")
(import b "libs/b")
(defn report [] (println (a.num) (b.num)))
KVIST
        cat > "$main" <<'KVIST'
(package main)
(import middle "middle")
(defn main [] (middle.report))
KVIST
    fi
    compile
    printf '\n;; same targets\n' >> "$main"
    compile
    grep -Fq '"imports_reused":true' "$work/timing.json"
    check_swap last first
    export KVIST_CACHE_DIR="$work/cache-$mode-edit"
    compile
    printf '\n;; changed entry and swapped targets\n' >> "$main"
    check_swap first last
done

# The compiler resolves ../sibling relative to the import spelling. The
# physical package also has a sibling, but changes there are irrelevant.
export KVIST_CACHE_DIR="$work/cache-relative"
main="$work/relative/main.kvist"
mkdir -p "$work/relative/sibling" "$work/physical/middle" "$work/physical/sibling"
ln -s ../physical/middle "$work/relative/middle"
mkdir -p "$work/relative/second/sibling"
ln -s ../../physical/middle "$work/relative/second/middle"
cat > "$main" <<'KVIST'
(package main)
(import x "middle")
(import y "second/middle")
(defn main [] (x.report) (y.report))
KVIST
cat > "$work/physical/middle/middle.kvist" <<'KVIST'
(package middle)
(import sibling "../sibling")
(defn report [] (println (sibling.num)))
KVIST
printf '(package sibling)\n(defn num [] -> int 1)\n' > "$work/relative/sibling/lib.kvist"
printf '(package sibling)\n(defn num [] -> int 2)\n' > "$work/physical/sibling/lib.kvist"
printf '(package sibling)\n(defn num [] -> int 3)\n' > "$work/relative/second/sibling/lib.kvist"
# Loading both links must preserve the two different sibling bindings.
actual=$(./kvist run "$main")
test "$actual" = "$(printf '1\n3')"
compile
printf '(package sibling)\n(defn num [] -> int 33)\n' > "$work/relative/sibling/lib.kvist"
check_changed_graph
printf '(package sibling)\n(defn num [] -> int 55)\n' > "$work/relative/second/sibling/lib.kvist"
check_changed_graph

# A linked single-file package is read through its explicit anchor, even
# though directory-based discovery normally skips symlinked files.
main="$work/file/main.kvist"
mkdir -p "$work/file/lib"
ln -s ../../physical/sibling/lib.kvist "$work/file/lib/example.kvist"
printf '(package sibling)\n(def other 23)\n' > "$work/file/lib/misc.kvist"
cat > "$main" <<'KVIST'
(package main)
(import example "lib/example")
(defn main [] (println (example.num)))
KVIST
compile
printf '(package sibling)\n(defn num [] -> int 44)\n' > "$work/physical/sibling/lib.kvist"
check_changed_graph
# Running the same entry via two linked directories must follow the
# sibling next to each link. Exercise graph and import snapshot lookups.
mkdir -p "$work/physical/entry"
ln -s ../physical/entry "$work/relative/entry"
ln -s ../../physical/entry "$work/relative/second/entry"
cat > "$work/physical/entry/main.kvist" <<'KVIST'
(package main)
(import sibling "../sibling")
(defn main [] (println (sibling.num)))
KVIST
main="$work/relative/entry/main.kvist"
check_changed_graph
main="$work/relative/second/entry/main.kvist"
check_changed_graph
printf '(package sibling)\n(defn num [] -> int 555)\n' > "$work/relative/second/sibling/lib.kvist"
check_changed_graph
printf '\n;; only the entry changed\n' >> "$main"
compile
grep -Fq '"imports_reused":true' "$work/timing.json"
printf '(package sibling)\n(defn num [] -> int 5555)\n' > "$work/relative/second/sibling/lib.kvist"
printf '\n;; entry and dependency changed\n' >> "$main"
check_changed_graph
printf 'Import symlink fingerprints and relative imports passed.\n'
