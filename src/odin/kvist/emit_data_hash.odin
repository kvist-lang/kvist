package kvist

import "core:strings"

// Like Data equality, hashing belongs to the representation runtime: it reads
// payload slices directly without retaining children, allocating, or depending
// on a source-package import. Hash the value's slice, never its backing node.
emit_data_hash_helpers :: proc(e: ^Emitter) {
    lines := strings.split_lines(DATA_HASH_HELPERS)
    defer delete(lines)
    for line in lines {
        emit_line(e, line)
    }
}

DATA_HASH_HELPERS :: `kvist_data_hash_mix :: proc "contextless"(value: u64) -> u64 {
    x := value
    x = (x ~ (x >> 30)) * 0xbf58476d1ce4e5b9
    x = (x ~ (x >> 27)) * 0x94d049bb133111eb
    return x ~ (x >> 31)
}
kvist_data_hash_rotate :: proc "contextless"(value: u64, shift: uint) -> u64 {
    return (value << shift) | (value >> (64-shift))
}
kvist_data_hash_text :: proc "contextless"(text: string) -> u64 {
    h := u64(14695981039346656037)
    for i := 0; i < len(text); i += 1 { h = (h ~ u64(text[i])) * 1099511628211 }
    return kvist_data_hash_mix(h ~ u64(len(text)))
}
kvist_data_hash :: proc "contextless"(value: Data) -> u64 {
    seed := u64(0x9e3779b97f4a7c15) * (u64(value.kind)+1)
    switch value.kind {
    case .Nil: return kvist_data_hash_mix(seed)
    case .Bool: return kvist_data_hash_mix(seed ~ u64(value.payload.bool_value))
    case .Int: return kvist_data_hash_mix(seed ~ transmute(u64)value.payload.int_value)
    case .Float:
        number := value.payload.float_value
        bits := transmute(u64)number
        if number == 0 { bits = 0 }
        if number != number { bits = 0x7ff8000000000000 }
        return kvist_data_hash_mix(seed ~ bits)
    case .String, .Symbol, .Keyword:
        return kvist_data_hash_mix(seed ~ kvist_data_hash_text(value.payload.text))
    case .Tagged:
        tag := kvist_data_hash_text(value.node.text)
        child := kvist_data_hash(value.node.items[0])
        return kvist_data_hash_mix(seed ~ tag ~ kvist_data_hash_rotate(child, 1))
    case .List, .Vector:
        h := seed
        for item in value.payload.items { h = kvist_data_hash_mix(h ~ kvist_data_hash(item)) }
        return kvist_data_hash_mix(h ~ u64(len(value.payload.items)))
    case .Set:
        sum, folded: u64
        for item in value.payload.items {
            h := kvist_data_hash_mix(kvist_data_hash(item))
            sum += h
            folded ~= h
        }
        return kvist_data_hash_mix(seed ~ kvist_data_hash_mix(sum) ~ kvist_data_hash_rotate(folded, 17) ~ u64(len(value.payload.items)))
    case .Map:
        sum, folded: u64
        for entry in value.payload.entries {
            key := kvist_data_hash(entry.key)
            val := kvist_data_hash(entry.value)
            pair := kvist_data_hash_mix(key ~ kvist_data_hash_rotate(val, 1) ~ 0x517cc1b727220a95)
            sum += pair
            folded ~= pair
        }
        return kvist_data_hash_mix(seed ~ kvist_data_hash_mix(sum) ~ kvist_data_hash_rotate(folded, 17) ~ u64(len(value.payload.entries)))
    }
    return kvist_data_hash_mix(seed)
}
`
