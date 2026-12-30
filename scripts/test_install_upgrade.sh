#!/bin/sh
# Use a deterministic build product so these checks exercise only the installer.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/kvist-upgrade.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cd "$work"
work=$(pwd -P)
mkdir -p scripts src/kvist/core src/kvist/data/collections src/odin/kvist_repl tools
cp "$root/scripts/install.sh" scripts/
cat >tools/odin <<'BUILD'
#!/bin/sh
set -eu
test "$1" = build
test "$BUILD" != fail
printf '%s\n' "$BUILD" >"${4#-out:}"
chmod +x "${4#-out:}"
BUILD
chmod +x tools/odin
export PATH="$work/tools:$PATH" BUILD=one
echo one >src/kvist/core/core.kvist
echo one >src/kvist/data/collections/read.kvist
echo one >src/odin/kvist_repl/runtime.odin

refused() {
  if ./scripts/install.sh "$1" >log 2>&1; then
    echo "Unexpected overwrite at $1" >&2
    exit 1
  fi
  grep -q 'new, empty directory' log
}

prefix="installed sdk"
mkdir -p "$prefix/bin" "$prefix/http" "$prefix/core" outside
echo keep >"$prefix/bin/unrelated"
echo keep >"$prefix/http/notes"
echo keep >"$prefix/core/notes"
echo keep >outside/kvist
ln -s ../outside "$prefix/live"
./scripts/install.sh "$prefix"
test "$(cat "$prefix/bin/kvist")" = one
test "$(cat "$prefix/http/notes")" = keep
test -L "$prefix/live"
rm "$prefix/.kvist-install-v1"
./scripts/install.sh "$prefix" # Identical unmarked installation.

# Refuse conflicts anywhere before publishing even the first file.
export BUILD=two
echo two >src/kvist/core/core.kvist
echo local >"$prefix/data/collections/read.kvist"
refused "$prefix"
test "$(cat "$prefix/data/collections/read.kvist")" = local
test "$(cat "$prefix/core/core.kvist")" = one
test "$(cat "$prefix/bin/kvist")" = one
echo one >"$prefix/data/collections/read.kvist"
mv "$prefix/data/collections" saved
ln -s "$work/saved" "$prefix/data/collections"
refused "$prefix"
test -L "$prefix/data/collections"
rm "$prefix/data/collections"
mv saved "$prefix/data/collections"

rm src/kvist/data/collections/read.kvist
echo new >src/kvist/core/new.kvist
echo mine >"$prefix/core/new.kvist"
refused "$prefix"
test "$(cat "$prefix/core/new.kvist")" = mine
rm "$prefix/core/new.kvist"
if BUILD=fail ./scripts/install.sh "$prefix"; then exit 1; fi
test "$(cat "$prefix/bin/kvist")" = one
test -f "$prefix/data/collections/read.kvist"
./scripts/install.sh "$prefix"
test "$(cat "$prefix/bin/kvist")" = two
test "$(cat "$prefix/core/core.kvist")" = two
test "$(cat "$prefix/core/new.kvist")" = new
test ! -e "$prefix/data/collections/read.kvist"
for path in bin/unrelated http/notes core/notes; do test "$(cat "$prefix/$path")" = keep; done

mkdir -p mixed/bin
echo keep >mixed/bin/kvist
refused mixed
test "$(cat mixed/bin/kvist)" = keep
test ! -e mixed/core
rm mixed/bin/kvist
cp "$prefix/bin/kvist" mixed/bin/kvist
refused mixed # A lone matching executable is not an installation.
rm mixed/bin/kvist
ln -s "$work/outside/kvist" mixed/bin/kvist
refused mixed
test -L mixed/bin/kvist
rm mixed/bin/kvist
rmdir mixed/bin
ln -s "$work/outside" mixed/bin
refused mixed
ln -s "$work/outside/kvist" mixed/.kvist-install-v1
refused mixed
test -L mixed/.kvist-install-v1
ln -s "$work/outside" link
refused link/
test "$(cat outside/kvist)" = keep
test ! -e outside/core
echo "Installer upgrade, conflict and preservation checks passed"
