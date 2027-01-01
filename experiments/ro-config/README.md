# Preview a museum configuration with installed Kvist

A curator wants to change the label “On loan” without disturbing the
existing exhibit records. Build a small offline program, export a
portable EDN document, edit it, and inspect the plan before making a
decision. The program has no apply operation.

The [typed review example](queries/README.md) uses the same planner
to preview eligible actions and total the fields they change.

## Run the whole workflow

From the Kvist repository, with Python 3, Git, tar, Odin on `PATH` and a
local Ro Next clone containing `f6ef5a3bed0d97ea608a30b6da8d2ae42cf821d7`, run

```sh
TMPDIR=/tmp python3 -Bu experiments/ro-config/verify.py --ro "$HOME/Projects/ro/ro-next"
```

The [driver](verify.py) creates a temporary home, installs standard
Kvist with [the installer](../../scripts/install.sh) and builds a
separate project with no `KVIST_ROOT` or experimental switches.
It archives four source files from the pinned revision. Three modules
provide the domain, bundle and planning APIs. The fourth file is their
test suite. No service, database or real workspace is involved.
The snapshot and all decisions in the example are synthetic. Only
the renderer and planner in the archive define Ro's rules.

Add `--keep` to inspect the project. The printed private scratch directory
contains a copy of the pinned sources. Keep it local and remove it when
finished. To use the compiled application, start in its `project` directory.

```sh
./config export snapshot.edn > desired.edn
./config validate desired.edn
./config plan desired.edn snapshot.edn
sed 's/"On loan"/"Visiting another museum"/' desired.edn > change.edn
./config plan change.edn snapshot.edn
```

The exported document contains the exhibit kind and its status. It
omits the workspace ID, curator, edit history and authority. Running
the unedited export through the planner yields two `no-op` actions.
The second plan leaves the kind untouched and contains this status action.

```clojure
{:family "status" :id "status-on-loan" :action "update" :code "ok" :fields [":label"]}
```

| Input prepared by the driver | Expected result |
| --- | --- |
| `rename.edn` | One label change at revision 5, exit 0 |
| `reorder.edn` | Only the display order changes, action `reorder`, exit 0 |
| `both.edn` | The label and order change together, action `update`, exit 0 |
| `immutable.edn` | Changing an in-use kind's status setting returns a blocked plan with `immutable-semantic-mismatch`, exit 3 |
| `bad.edn` | A status points to a missing kind. Both validation and planning print `bad.edn: invalid-internal-reference` on stderr with no plan, exit 1 |
| `broken.edn` | The EDN reader reports the location of an unterminated map, exit 1 |
| `unordered.edn` as the target | Valid EDN in a different schema order fails with `invalid-evidence`, exit 1 |

The driver compares all input files byte for byte before and after,
then repeats the original export and plan. [The Kvist tests](checks/main.kvist)
also encode the same in-memory snapshot before and after planning.

## Is the display order the only change?

The pinned planner checks how many fields changed and searches the field
list for `":order"`. The driver tries a second implementation inside the
temporary archive. It imports `kvist:coll` and asks a single question about
the planner's managed Data vector.

```clojure
(let [[field status] (coll.single fields)]
  (cond
    (= status .Empty) (action-row family id "no-op" "ok" fields)
    (and (= status .One) (= (data.string field) ":order"))
      (action-row family id "reorder" "ok" fields)
    :else (action-row family id "update" "ok" fields)))
```

An empty vector and a vector with two fields both return a nil item.
Only `.One` makes it meaningful to read the string. The application keeps
the complete vector for the report, including both fields in `both.edn`.
The [Vev owner query](../functional-vev/README.md#trying-the-same-query-in-vev)
uses the same operation on a native neighbor traversal.

The driver compares the complete output and exit code for five plans
across both implementations. It runs 17 upstream and five preview tests
with memory tracking on each version, then restores the original planner
and checks the build cache. The application checkout stays unchanged.

## Change code and find its callers

From the same `project` directory, these commands work against the copy.

```sh
unset KVIST_ROOT
export CONFIG_FIXTURES="$PWD"
../standard/bin/kvist lookup preview/preview.kvist plan.plan-v1
../standard/bin/kvist references preview/preview.kvist plan.plan-v1 --root .
../standard/bin/kvist eval preview/preview.kvist '(bundle.validation-code-text .Invalid-Internal-Reference)'
../standard/bin/kvist test checks/main.kvist --track-memory --ownership-audit
```

The evaluator prints `invalid-internal-reference`. The driver also
shifts the call down one line in an unsaved buffer, follows it to
`plan.kvist:449:7` and checks references in both the preview and upstream
tests. A temporary typo in the preview must point to the offending
Kvist call when checking the CLI.

The first build starts with an empty cache. The second must hit the
same graph and repeat its diagnostics. A same-size edit of a message
in the archived bundle module retains its modification time. The next
build must miss and the executable must print the new diagnostic.
Restoring the file must recover the old cache entry, message and plans.
The driver reports build times, including Odin, for local comparison.

The [actor index comparison](keyed/README.md) tests a second part of
the export. It compares repeated membership scans with a single
`coll.by-key!` pass over the actors, including duplicates and missing IDs.

## What the exercise exposed

* The [preview](preview/preview.kvist) fits in two functions. An immutable
  `data.assoc` supplies the current state to the planner. The [CLI](cli/main.kvist)
  handles files, exit codes and errors. It needs no application sidecar,
  custom protocol or new collection operation.
* The pinned planner checks evidence keys in order. Omitting
  `:current nil` from [the snapshot](snapshot.edn) makes `data.assoc`
  append the field after `:dependencies`. Reserving the field second
  preserves the expected order. A schema-specific message naming the
  misplaced key would have saved a trip into the planner.
* In this external project there is no Git root for the editor to
  discover. Use `--root .` to find sibling packages and callers.
  Tests run from a build directory, so the examples use
  `CONFIG_FIXTURES` for the absolute fixture directory.
* The comparison covers projection, validation and planning from
  existing facts. Collecting those facts from a running workspace,
  applying changes, and handling concurrent updates are outside its scope.

### Observed on 31 December 2026

With standard Kvist `bba8a185` and Odin `dev-2026-09:a2fb372b7` on
macOS arm64, the isolated installation built the CLI against 4,460
lines of pinned application modules. All 17 original tests and four
preview tests passed with memory tracking. The original suite reported
two conservative KVO008 warnings about the result of
`with-extracted-dependencies-v1`. One of those sites, in the bundle
module, was also present when building and testing the preview. Neither
the new code nor the preview tests introduced a warning site.

| Build | Graph | Packages reused | Elapsed including Odin |
| --- | --- | ---: | ---: |
| Empty cache | Miss | 0 | 767 ms |
| Repeat | Hit | 12 | 743 ms |
| Edited library | Miss | 9 | 1,157 ms |
| Restored library | Hit | 12 | 711 ms |

These are single runs on a shared machine. An exact graph hit still
invokes Odin. The checks rely on cache decisions and application
behavior, with no speed threshold.
