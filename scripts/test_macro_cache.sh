#!/usr/bin/env sh
# Run after building the CLI in the repository root.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/kvist-macro-cache.XXXXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
export KVIST_CACHE_DIR="$work/cache"
unset KVIST_NO_COMPILE_CACHE
src="$work/program"
mkdir -p "$src/support"
cat > "$src/support/support.kvist" <<'KVIST'
(package support)
(defmacro text []
  (let [name (read-file "which")
        value (read-file name)]
    (quasiquote (unquote value))))
KVIST

# Only the procedure body changes, so a stale package artifact cannot hide
# behind a changed declaration or interface hash.
cat > "$src/main.kvist" <<'KVIST'
(package main)
(import support "support")
(defn main [] (println (support.text)))
KVIST

run_template() {
    actual=$(./kvist run "$src/main.kvist" --explain-cache 2>"$work/log") ||
        { cat "$work/log" >&2; exit 1; }
    if [ "$actual" != "$1" ] || ! grep -Fq "cache: $2" "$work/log"; then
        printf 'expected %s (%s), got %s\n' "$1" "$2" "$actual" >&2
        cat "$work/log" >&2
        exit 1
    fi
}

printf first > "$src/which"
printf hello > "$src/first"
printf other > "$src/second"
run_template hello miss
run_template hello hit
grep -Fq '/first (read-file)' "$work/log"
printf 'world!' > "$src/first"
run_template 'world!' miss
grep -Fq 'macro input changed or unreadable' "$work/log"
(export KVIST_CACHE_DIR="$work/fresh"; run_template 'world!' miss)

# Preserve both size and mtime to exercise content validation.
touch -r "$src/first" "$work/stamp"
printf 'again!' > "$src/first"
touch -r "$work/stamp" "$src/first"
run_template 'again!' miss
printf second > "$src/which"
run_template other miss
grep -Fq '/second (read-file)' "$work/log"
printf stale > "$src/first"
run_template other hit

# Both frontend-check and the package graph have warm entries when the
# active input disappears. Neither may hide the expansion error.
./kvist frontend-check "$src/main.kvist"
./kvist frontend-check "$src/main.kvist" --explain-cache 2>"$work/log"
grep -Fq 'cache: hit' "$work/log"
rm "$src/second"
for command in frontend-check run; do
    if ./kvist "$command" "$src/main.kvist" 2>"$work/log"; then
        printf 'expected %s to reject a missing macro input\n' "$command" >&2
        exit 1
    fi
    grep -Fq 'compile-time read-file could not read file:' "$work/log"
    grep -Fq '/second' "$work/log"
done

# A symlink to the entry file has its own relative read-file anchor.
mkdir -p "$work/local" "$work/alias"
cat > "$work/local/main.kvist" <<'KVIST'
(defmacro def-template []
  (let [text (read-file "template.html")]
    (quasiquote (def template: string (unquote text)))))
(def-template)
(defn main [] (println template))
KVIST
printf original > "$work/local/template.html"
ln -s ../local/main.kvist "$work/alias/main.kvist"
./kvist frontend-check "$work/local/main.kvist"
if ./kvist frontend-check "$work/alias/main.kvist" 2>"$work/log"; then
    printf 'expected a missing input relative to the symlinked entry file\n' >&2
    exit 1
fi
grep -Fq '/alias/template.html' "$work/log"
