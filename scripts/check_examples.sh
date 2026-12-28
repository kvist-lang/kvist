#!/usr/bin/env sh

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

odin build src/cli/kvist -o:speed

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT INT TERM

run_odin() {
    attempt=1
    while :; do
        "$@" && return 0
        status=$?
        if [ "$attempt" -ge 3 ]; then
            return "$status"
        fi
        printf 'retrying after odin exited with %s: %s\n' "$status" "$*" >&2
        attempt=$((attempt + 1))
    done
}

find examples/collections \
     examples/coverage \
     examples/data \
     examples/interop \
     examples/language \
     examples/packages \
     examples/visual \
     -name '*.kvist' \
     ! -path 'examples/visual/simple-game/*' \
     ! -path 'examples/coverage/packages/order-independent/*' \
     -print |
sort |
while IFS= read -r input; do
    name=$(basename "$input" .kvist)
    output="$tmp_dir/$name.odin"
    map="$tmp_dir/$name.map"

    printf 'checking %s\n' "$input"
    if [ "$input" = "examples/collections/ownership-warnings.kvist" ]; then
        warnings="$tmp_dir/ownership-warnings.txt"
        ./kvist compile "$input" -o "$output" --map "$map" --ownership-audit 2>"$warnings"
        for expected in \
            'owned local xs is never deleted or returned' \
            'owned local xs is overwritten before cleanup' \
            'owned local xs is used after ownership transfer' \
            'borrowed value escapes owner' \
            'borrowed value is used after owner'
        do
            if ! grep -q "$expected" "$warnings"; then
                printf 'failed: missing expected ownership warning: %s\n' "$expected" >&2
                cat "$warnings" >&2
                exit 1
            fi
        done
        if [ "$(grep -c 'warning\[' "$warnings")" -ne 5 ]; then
            printf 'failed: ownership warning fixture emitted unexpected warnings\n' >&2
            cat "$warnings" >&2
            exit 1
        fi
    else
        ./kvist "$input" -o "$output" --map "$map"
    fi
    # The call spelling must point back to the original bytes, including
    # uses reached through threading, macros and imported specializations.
    ./kvist lifetimes "$input" --calls > "$tmp_dir/calls.tsv"
    LC_ALL=C awk -F '\t' -v file="$input" '
        NR == FNR { source[FNR] = $0; next }
        FNR == 1 { if (NF != 11 || $4 != "call" || $11 != "detail") exit 1; next }
        NF != 11 || $1 != file || $2 < line || ($2 == line && $3 < col) ||
        $4 == "" || $3 < 1 || substr(source[$2], $3, length($4)) != $4 || seen[$0]++ {
            print "invalid call location or ordering", $0
            exit 1
        }
        { line = $2 + 0; col = $3 + 0 }
    ' "$input" "$tmp_dir/calls.tsv"
    if grep -Eq '^package tests$' "$output"; then
        run_odin odin test "$output" -file -define:ODIN_TEST_THREADS=1
    else
        run_odin odin check "$output" -file -no-entry-point
    fi
done

printf 'checked all examples\n'
