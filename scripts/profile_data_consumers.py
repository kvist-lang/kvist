#!/usr/bin/env python3
"""Instrument a generated flat Odin program, leaving production sources alone."""
import re
import sys
from pathlib import Path


# Counts are calls, not timings. Recursive equality/hash and calls used for
# validation are included. Size 512 is the overflow bucket (512 or more).
VALUE_HOOKS = {
    "get": "value", "get_present": "value", "contains": "value",
    "assoc": "collection", "dissoc": "collection", "equal": "a",
    "hash": "value", "count": "value", "item_at": "value",
    "key_at": "value", "value_at": "value",
}
EXTRA_HOOKS = {
    "map_build_index": ("map-created", ".Map", "len(node.entries)"),
    "make_text": ("text-created", "kind", "len(value)"),
    "make_tagged": ("tagged-created", ".Tagged", "1"),
}


def instrument(source: str) -> str:
    names = list(VALUE_HOOKS) + [v[0] for v in EXTRA_HOOKS.values()]
    names += ["sequence-created", "retain-node", "release-node"]

    def hook(name, body):
        nonlocal source
        pattern = rf"(?m)^(kvist_data_{name} :: proc\b[^{{]*\{{)"
        source, count = re.subn(pattern, lambda m: m[0] + "\n    " + body + "\n", source)
        if count != 1:
            raise ValueError(f"expected one runtime hook for {name}, found {count}")

    for name, value in VALUE_HOOKS.items():
        hook(name, f"kvist_data_profile_value({names.index(name)}, {value})")
    for name, (label, kind, size) in EXTRA_HOOKS.items():
        hook(name, f"kvist_data_profile_record({names.index(label)}, {kind}, {size})")
    for name in ("retain", "release"):
        hook(name, f"if value.node != nil {{ kvist_data_profile_value({names.index(name + '-node')}, value) }}")

    # All seven publishing paths for owned sequence nodes, including frozen
    # buffers, splices, unique sets, and immutable updates. Record final size.
    pattern = r"(?m)^([ \t]*)return Data\{kind = (kind|\.Set|\.Vector|collection\.kind), payload = \{items = node.items\[:\]\}, node = node\}"
    def sequence(match):
        return (f"{match[1]}kvist_data_profile_record({names.index('sequence-created')}, "
                f"{match[2]}, len(node.items))\n" + match[0])
    source, count = re.subn(pattern, sequence, source)
    if count != 7:
        raise ValueError(f"expected seven sequence publishing paths, found {count}")

    phases = []

    def phase(match):
        name = match[1]
        phases.append(name)
        return match[0] + f'\n    kvist_data_profile_begin()\n    defer kvist_data_profile_dump("{name}")\n'

    source = re.sub(r"(?m)^(profile_[A-Za-z0-9_]+) :: proc\b[^\{]*\{", phase, source)
    if len(phases) != 8:
        raise ValueError(f"expected eight consumer phases, found {phases}")
    quoted_names = ", ".join(f'"{name}"' for name in names)
    source += f'''
// Temporary single-threaded profiling harness; excluded from production code.
kvist_data_profile_active: bool
kvist_data_profile_counts: [{len(names)}][12][513]u64
kvist_data_profile_names := [{len(names)}]string{{{quoted_names}}}
kvist_data_profile_begin :: proc() {{
    kvist_data_profile_counts = {{}}
    kvist_data_profile_active = true
}}
kvist_data_profile_record :: proc "contextless"(op: int, kind: Data_Kind, size: int) {{
    if kvist_data_profile_active {{ kvist_data_profile_counts[op][int(kind)][min(size, 512)] += 1 }}
}}
kvist_data_profile_value :: proc "contextless"(op: int, value: Data) {{
    if !kvist_data_profile_active {{ return }}
    size := 0
    #partial switch value.kind {{
    case .Map: size = len(value.payload.entries)
    case .List, .Vector, .Set: size = len(value.payload.items)
    case .String, .Symbol, .Keyword: size = len(value.payload.text)
    case .Tagged: size = 1
    }}
    kvist_data_profile_record(op, value.kind, size)
}}
kvist_data_profile_dump :: proc(phase: string) {{
    kvist_data_profile_active = false
    for operations, op in kvist_data_profile_counts {{
        for kinds, kind in operations {{
            for calls, size in kinds {{
                if calls > 0 {{ fmt.printf("%s\\t%s\\t%v\\t%d\\t%d\\n", phase, kvist_data_profile_names[op], Data_Kind(kind), size, calls) }}
            }}
        }}
    }}
}}
'''
    return source


if __name__ == "__main__":
    path = Path(sys.argv[1])
    path.write_text(instrument(path.read_text()))
