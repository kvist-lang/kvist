#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
  echo "usage: scripts/install.sh <destination>" >&2
  exit 2
fi

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(dirname -- "$script_dir")

refuse() {
  echo "Cannot safely replace $1. Keep this directory and install Kvist in a new, empty directory." >&2
  exit 1
}

case "$1" in ""|/|.|..) refuse "$1" ;; esac
name=$(basename -- "$1")
case "$name" in /|.|..) refuse "$1" ;; esac
parent=$(dirname -- "$1")
mkdir -p -- "$parent"
destination=$(CDPATH='' cd -- "$parent" && pwd -P)/$name
[ ! -L "$destination" ] || refuse "$destination"
mkdir -p "$destination"
work=$(mktemp -d "$destination/.kvist-install.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
staging="$work/new"
marker=.kvist-install-v1

relocate_odin_imports() {
  for source_file in "$1"/*.kvist; do
    [ -f "$source_file" ] || continue
    relocated_file="$source_file.relocated"
    sed 's#"\.\./\.\./odin/#"../odin/#g' "$source_file" >"$relocated_file"
    mv "$relocated_file" "$source_file"
  done
}

mkdir -p "$staging/bin" "$staging/odin"
odin build "$repo_root/src/cli/kvist" -o:speed -out:"$staging/bin/kvist"
test -x "$staging/bin/kvist"

for package_dir in "$repo_root"/src/kvist/*; do
  [ -d "$package_dir" ] || continue
  package=${package_dir##*/}
  cp -R "$package_dir" "$staging/$package"
  # Installed packages are one directory closer to their Odin runtimes than
  # packages in the repository's src/kvist layout.
  relocate_odin_imports "$staging/$package"
done
for runtime_dir in "$repo_root"/src/odin/*; do
  [ -d "$runtime_dir" ] || continue
  runtime=${runtime_dir##*/}
  [ "$runtime" = kvist ] && continue
  cp -R "$runtime_dir" "$staging/odin/$runtime"
done

# Track only shipped files. A user may keep other packages, commands
# or local notes alongside them, including packages Kvist used to ship.
(cd "$staging" && find . -type f -exec cksum {} +) >"$work/next"
cd "$destination"

# Install paths come from this checkout or a previous Kvist inventory.
# Walk each path from the root before reading or replacing the leaf.
check_path() {
  case "$1" in ./bin/kvist|./*/*.kvist|./*/*.odin) ;; *) refuse "$1" ;; esac
  rest=${1#./}
  case "$rest" in .*|*/.*|*//*|*[!a-zA-Z0-9_./-]*) refuse "$1" ;; esac
  dir=.
  while [ "$rest" != "${rest#*/}" ]; do
    dir="$dir/${rest%%/*}"
    if [ -L "$dir" ] || { [ -e "$dir" ] && [ ! -d "$dir" ]; }; then refuse "$dir"; fi
    rest=${rest#*/}
  done
  if [ -L "$1" ] || { [ -e "$1" ] && [ ! -f "$1" ]; }; then refuse "$1"; fi
}

# Check all conflicts before publishing any files. A byte-identical
# unmarked installation may be adopted without running its binary.
[ ! -L "$marker" ] || refuse "$marker"
if [ -e "$marker" ]; then
  [ -f "$marker" ] || refuse "$marker"
  grep -q ' [.]/bin/kvist$' "$marker" || refuse "$marker"
  while read -r sum size path; do
    check_path "$path"
    [ -f "$path" ] || refuse "$path"
    [ "$(cksum "$path")" = "$sum $size $path" ] || refuse "$path"
  done <"$marker"
fi
matching=0
total=0
while read -r sum size path; do
  total=$((total+1))
  check_path "$path"
  if [ -e "$path" ]; then
    if [ -f "$marker" ]; then
      grep -Fxq "$(cksum "$path")" "$marker" || refuse "$path"
    else
      cmp -s "$path" "$staging/$path" || refuse "$path"
      matching=$((matching+1))
    fi
  fi
done <"$work/next"
if [ "$matching" -gt 0 ] && [ "$matching" -ne "$total" ]; then refuse "$destination"; fi

if [ -f "$marker" ]; then
  while read -r sum size path; do
    if [ ! -f "$staging/$path" ]; then rm -f "$path"; fi
  done <"$marker"
fi
while read -r sum size path; do
  mkdir -p "${path%/*}"
  mv "$staging/$path" "$path"
done <"$work/next"
mv "$work/next" "$marker"
