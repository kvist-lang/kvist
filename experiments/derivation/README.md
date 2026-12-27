# Generating Kvist functions from declarations

A [small library](codec/codec.kvist) generates a Data encoder and a
function that names an enum variant. The [caller](app/main.kvist) chooses
the type and the public procedure name.

```clojure
(import codec "../codec")
(import m "../model")

(derive codec.to-data m.User user-to-data)
(derive codec.enum-label m.Mode mode-label)
```

The model and the library both declare a type named `User`. The caller's
alias `m` selects the [model](model/model.kvist). The encoder makes a Data
map with keyword keys in field order. Its policy accepts `int`, `i64`,
`string`, `bool` and `Data` fields. The enum generator uses source names
for labels and returns `"unknown"` for an unrecognized value. Both
policies live in Kvist macros.

For a larger example see the [record codec](records/README.md). It
derives an encoder and a strict decoder for a record with a child
struct, an enum and an opaque Data field. The generators share a key
mapping written as ordinary typed Kvist functions.

## Reproduce

Run the [verifier](verify.py) from the repository root with Python 3 and
Odin on the path. It builds a temporary CLI, copies the fixtures and uses
a private cache. Pass `--compiler /path/to/kvist` to reuse a build with
`-define:KVIST_EXPERIMENTAL_DERIVATION=true`.

```sh
python3 -B experiments/derivation/verify.py
```

The [four tests](tests/main.kvist) cover the two `User` types, a retained
Data child and cloned text after the source leaves scope, a declaration
from an ordinary macro, and explicit enum values. They run with memory
tracking and ownership auditing. The verifier compares the generated
encoder with a handwritten function after renumbering temporary variables
in order of use. The generated procedure maps to the caller's `derive`
form. Editor navigation points to its requested name.

The program prints two lines.

```text
{:id 7 :name "Ada"}
Write
```

Without changing the caller, the verifier renames an imported field and
an enum variant in separate runs. Both edits preserve file size and
modification time. It also changes the library's key policy, checks a
rejected field type and a private type, and restores the original inputs
between trials. Two REPL sessions redefine a one-field struct with a
second field. A request in the context file and a request at the prompt
both see it immediately. See the [macro reference](../../docs/macros.md#deriving-a-function)
for the syntax and current restrictions.

Changing `name` to `[]string` in the imported model produces two
locations. The following excerpt omits the path prefixes and macro
expansion stack.

```text
main.kvist:6:1: to-data cannot encode field name
  (derive codec.to-data m.User user-to-data)
  ^
model.kvist:2:27: note: field declared here
  (defstruct User [id: i64, name: []string])
                            ^
```

The JSONL REPL reports an error and a note with separate source ranges.
The verifier checks imported declarations, submitted editor buffers and
previous definitions in `<session>`. After a rejected layout edit, the
previous encoder still works. A later valid edit regenerates it.

The [application verifier](../static-extensions/applications/README.md#deriving-functions-for-vev)
also exercises both generators against a pinned Vev source tree. Use
`--derive` to include this check.
