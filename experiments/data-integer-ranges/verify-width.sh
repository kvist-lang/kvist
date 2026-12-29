#!/bin/sh
# Run the same generated code on the host and on a 32-bit WASI target.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"${1:-kvist}" compile "${2:-$here/width/main.kvist}" --ownership-audit -o "$work/main.odin"
odin run "$work/main.odin" -file -warnings-as-errors -thread-count:2 -out:"$work/native"
odin check "$work/main.odin" -file -warnings-as-errors -thread-count:2 -target:linux_i386
odin build "$work/main.odin" -file -warnings-as-errors -thread-count:2 -target:wasi_wasm32 -out:"$work/width.wasm"
result=$(node --input-type=module - "$work/width.wasm" <<'JS'
import {readFile} from "node:fs/promises"
import {WASI} from "node:wasi"
const wasi = new WASI({version: "preview1"})
const {instance} = await WebAssembly.instantiate(await readFile(process.argv[2]), {
  wasi_snapshot_preview1: wasi.wasiImport,
})
process.exitCode = wasi.start(instance)
JS
)
echo "$result"
test "$result" = "4 checked"
