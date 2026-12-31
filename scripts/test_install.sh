#!/bin/sh
# Exercise the installed CLI and standard packages outside the source tree.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
"$root/scripts/test_install_upgrade.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/kvist-install.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
work=$(cd "$work" && pwd -P)
unset KVIST_ROOT
export KVIST_CACHE_DIR="$work/cache"
prefix="$work/kvist sdk"
"$root/scripts/install.sh" "$prefix"
cli="$prefix/bin/kvist"
mkdir "$work/consumer"
cd "$work/consumer"
test "$("$cli" root)" = "$prefix"
for package in batch runs xf coll data/collections condition debug odin/kvist_condition odin/kvist_repl; do
    test -d "$prefix/$package"
done
"$cli" check "$root/examples/language/conditions.kvist"
"$cli" check "$root/examples/reload/reload_step_demo/main.kvist"

# Check explicit adapters with only the installed libraries available.
cp -R "$root/experiments/callable" callable
cp -R "$root/experiments/collection-contracts" readings
cp -R "$root/experiments/core-foundations/lookup" lookup
for suite in callable readings readings/access readings/selection readings/keyed readings/methods readings/text readings/cursor readings/rows \
             readings/construction/optional readings/runs readings/runs/cursor readings/counts readings/batches \
             readings/extrema readings/extrema/compat readings/extrema/compat/coll lookup; do
    "$cli" test "$suite/main.kvist" --ownership-audit --track-memory
done

# A library, a report and an unrelated consumer share only the installed SDK.
mkdir open-transforms collection-contracts
cp -R readings/signal collection-contracts/
for package in batch billing distance example standard; do
    cp -R "$root/experiments/open-transforms/$package" open-transforms/
done
cp -R "$root/experiments/mapcat-reducible" mapcat-reducible
"$cli" test mapcat-reducible/main.kvist --track-memory --ownership-audit
"$cli" test open-transforms/standard/main.kvist --track-memory --ownership-audit
"$cli" lookup open-transforms/standard/main.kvist xf.step | grep -F "$prefix/xf/xf.kvist"
report=$("$cli" run open-transforms/example/main.kvist)
test "$report" = "Batches [145, 50]
Revenue 195
First batch 145" || { echo "Unexpected report: $report" >&2; exit 1; }

run_suite() {
    cp "$root/$1" main.kvist
    echo "Testing installed packages with $1"
    "$cli" test main.kvist --track-memory --ownership-audit
}

run_suite examples/coverage/packages/ownership-data-api-tests.kvist
run_suite examples/coverage/packages/core-collection-tests.kvist
"$cli" lookup main.kvist find-index | grep -F "$prefix/coll/algorithms.kvist"
"$cli" lookup main.kvist some | grep -F "$prefix/coll/algorithms.kvist"
run_suite examples/coverage/packages/transform-exit-tests.kvist
run_suite experiments/core-foundations/native-maps/main.kvist
"$cli" lookup main.kvist c.reduce-kv | grep -F "$prefix/core/maps.kvist"
run_suite experiments/data-integer-ranges/generated/vev/reassignment/main.kvist
"$cli" lifetimes main.kvist --locals >locals.tsv
grep -F 'current (from 9:17 or 12:26 via 16:23)' locals.tsv

cp "$root/experiments/static-extensions/stdlib/implicit/main.kvist" main.kvist
test "$("$cli" run main.kvist)" = 165
cp "$root/benchmarks/agent_changes/borrow/start.kvist" main.kvist
"$cli" lifetimes main.kvist --locals >locals.tsv
awk -F '\t' '$2 == 4 && $3 == 5 && $6 == 2 && $7 == 9 && $8 == "diagnostic" && $9 ~ /^KVO005 / {found=1} END {exit !found}' locals.tsv
if "$cli" frontend-check main.kvist >diagnostic.txt 2>&1; then
    echo "Installed compiler accepted an escaping local view" >&2
    exit 1
fi
grep -F 'error[KVO005/invalid-borrow-lifetime]' diagnostic.txt
grep -F 'note: local storage originates here' diagnostic.txt

cp "$root/experiments/data-integer-ranges/generated/vev/mixed/main.kvist" main.kvist
printf '(package tests)\n(import arr "kvist:arr")\n' >aliases.kvist
"$cli" package-context main.kvist | grep 'anchored.*import.*kvist:arr'
mv main.kvist values.kvist
"$cli" package-context values.kvist | grep 'excluded.*import.*kvist:arr'
"$cli" package-context values.kvist --directory | grep 'directory.*import.*kvist:arr'
"$cli" lifetimes values.kvist --directory --locals >locals.tsv
test "$(grep -c 'cleanup-needed' locals.tsv)" = 3
"$cli" test values.kvist --ownership-audit --track-memory
echo "Installed CLI, libraries, diagnostics and directory inspection passed"
