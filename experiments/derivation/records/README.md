# A record codec in Kvist

The [typed library](typed/codec.kvist) writes a native record as Data
and reads it back with strict key checking. The generators have ordinary typed macro parameters. The
[comparison library](codec/codec.kvist) uses the earlier derivation
experiment. Both import the same [Kvist helpers](support/support.kvist)
for child validation, enum encoding, key translation and error paths.

```clojure
(import data "kvist:data")
(import codec "../typed")

(defstruct Address [city: string, postal-code: i64])
(defenum Access [Owner Read-Only])
(defstruct User [user-id: i64, home: Address, role: Access, active?: bool :default true, extra: Data])

(codec.defchild-encoder encode-Address Address)
(codec.defenum-encoder encode-Access Access)
(codec.defencoder encode-user User)
(codec.defdecoder decode-user User)
```

For this input

```clojure
(encode-user (User 7 (Address "Ås" 1430) .Read-Only false '{:notes ["å"]}))
```

the external representation is

```clojure
{:id 7 :address {:city "Ås" :postal-code 1430}
 :role :read-only :active false :extra {:notes ["å"]}}
```

## Choosing an encoder for each field

A final map on `codec.defencoder` or `codec.defchild-encoder` names the
procedure to call for each child. The [location package](location/location.kvist)
exports a generated `write` procedure and a handwritten `summary`. Both
accept a `Place` and return Data.

```clojure
(import loc "../location")

(defstruct Contact [home: loc.Place, office: loc.Place, role: Access])

(codec.defencoder write-contact Contact
  {:role encode-Access :office loc.write :home loc.write})
(codec.defdecoder read-contact Contact)

(codec.defencoder public-contact Contact
  {:home loc.summary :office loc.write :role encode-Access})
```

`write-contact` supports a round trip through `read-contact`. The public
projection keeps only the city at the home address, so it is output-only.

```clojure
(public-contact (Contact (loc.Place "Ås" "NO") (loc.Place "Paris" "FR") .Owner))
;; => {:address "Ås" :office {:city "Paris" :country "FR"} :role :owner}
```

Use native field names in the binding map. The `:home` binding expands
to a direct call on the record's `.home` field before the result is
stored under `:address`. Map order is irrelevant. An explicit map must
cover every child exactly once. Expansion rejects unknown fields,
duplicate entries and malformed bindings. The ordinary type checker
checks the generated calls. Omitting the map keeps the original
`encode-<Type>` convention for local types.

## Where the policy lives

The public function `wire-key` renames `user-id` and `home`. It delegates
to a private helper for the shared `active?` convention. The encoder and
decoder call this procedure directly for each outer field. The
earlier library wraps this same expression in `build-call`. Runtime code can also call `codec.wire-key`. If
two fields would share a key, both generators reject the declaration.
The diagnostic includes the request and the source field.

The encoder writes fields in declaration order. Each generator inspects
only its own type. For an unchanged set of field names, the decoder
calls [`data.decode-strict`](../../../docs/data.md#typed-boundaries)
directly. Otherwise it translates the keys present in the input with a
generated lookup table. Each retained pair goes into a single buffer.
Input maps have unique keys and expansion rejects collisions, so the
decoder can transfer the buffer into one immutable map before decoding.
An unknown key releases the partially filled buffer.
A missing `:active` receives the declared default. Explicit nil fails.
The decoder returns `[result failure success]` and translates failure
paths back to external names. For example, a boolean city reports
`at [:address :city]: expected :string, got :bool`.

This example targets small records. Aliases apply at the outer boundary. Nested
records keep native field names and Data payloads stay opaque. Direct
field support covers `int`, `i64`, `bool`, `string` and `Data`. Named
children and enums need a corresponding encoder. Use
ASCII enum variants with distinct lowercase spellings, as in
`Read-Only` and `:read-only`. An out-of-range native enum value emits
Data nil and will fail strict decoding.

## Reproduce

Run the [verifier](verify.py) from the repository root with Python and
Odin available.

```sh
python3 -B experiments/derivation/records/verify.py --typed
python3 -B experiments/derivation/records/verify.py
```

The first run enables only `KVIST_EXPERIMENTAL_TYPED_MACROS`. The second
enables only `KVIST_EXPERIMENTAL_DERIVATION` and `KVIST_EXPERIMENTAL_BUILD_CALL`.
Both use the [same assertions](tests/main.kvist). The verifier adapts
the generator calls in a temporary copy. The typed run also compares
generated functions with [handwritten ones](typed-tests/main.kvist)
on identical valid and invalid messages. Pass `--compiler /path/to/kvist`
to reuse a matching binary. It runs nine memory-tracked tests with cold
and warm caches, different caller aliases and an edit to the imported
child package. Coverage includes EDN round trips, per-field projections,
defaults, invalid enum values, unknown keys and results and errors that
outlive the source scope. Separate checks inspect the generated calls,
reject invalid encoder requests and locate an alias collision in an
imported model.
