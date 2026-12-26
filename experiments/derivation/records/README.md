# A derived record codec

This [Kvist library](codec/codec.kvist) writes a native record as Data
and reads it back with strict key checking. The [caller](tests/main.kvist)
uses four named functions.

```clojure
(import data "kvist:data")
(import codec "../codec")

(defstruct Address [city: string, postal-code: i64])
(defenum Access [Owner Read-Only])
(defstruct User [user-id: i64, home: Address, role: Access, active?: bool :default true, extra: Data])

(derive codec.child-encoder Address encode-Address)
(derive codec.enum-encoder Access encode-Access)
(derive codec.encoder User encode-user)
(derive codec.decoder User decode-user)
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

## Where the policy lives

The public function `wire-key` renames `user-id` and `home`. It delegates
to a private helper for the shared `active?` convention. The encoder and
decoder run the same [build-time call](../../buildtime/README.md#sharing-a-field-name-function)
for each outer field. Runtime code can also call `codec.wire-key`. If
two fields would share a key, both generators reject the declaration.
The diagnostic includes the request and the source field.

The encoder writes fields in declaration order. For a named child it
calls `encode-<Type>` directly. Each generator inspects only its own
type. The decoder translates the keys present in the input with a
generated lookup table, then calls
[`data.decode-strict`](../../../docs/data.md#typed-boundaries).
A missing `:active` receives the declared default. Explicit nil fails.
The decoder returns `[result failure success]` and translates failure
paths back to external names. For example, a boolean city reports
`at [:address :city]: expected :string, got :bool`.

This example targets small records. Each top-level key translation uses
immutable `data.assoc`. Aliases apply at the outer boundary. Nested
records keep native field names and Data payloads stay opaque. Direct
field support covers `int`, `i64`, `bool`, `string` and `Data`. Named
children and enums need a corresponding encoder in the caller. Use
ASCII enum variants with distinct lowercase spellings, as in
`Read-Only` and `:read-only`. An out-of-range native enum value emits
Data nil and will fail strict decoding.

## Reproduce

Run the [verifier](verify.py) from the repository root with Python and
Odin available.

```sh
python3 -B experiments/derivation/records/verify.py
```

The verifier builds a temporary CLI with
`KVIST_EXPERIMENTAL_DERIVATION=true` and
`KVIST_EXPERIMENTAL_BUILD_CALL=true`. Pass `--compiler /path/to/kvist`
to reuse a matching binary. It runs six memory-tracked tests with cold
and warm caches and a different caller alias. They include an EDN text
round trip, defaults, invalid enum values, unknown keys and results and
errors surviving the source scope. Separate checks verify the location
of an alias collision in an imported model.
