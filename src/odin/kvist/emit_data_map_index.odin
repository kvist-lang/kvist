package kvist

import "core:strings"

// The index is owned by the immutable map node. Slots contain entry positions,
// never Data references, so indexing does not affect traversal or ownership.
emit_data_map_index_helpers :: proc(e: ^Emitter) {
    lines := strings.split_lines(DATA_MAP_INDEX_HELPERS)
    defer delete(lines)
    for line in lines {
        emit_line(e, line)
    }
}

DATA_MAP_INDEX_HELPERS :: `// Internal benchmark override; ordinary builds use 32 entries.
KVIST_DATA_MAP_INDEX_THRESHOLD :: #config(KVIST_DATA_MAP_INDEX_THRESHOLD, 32)
#assert(KVIST_DATA_MAP_INDEX_THRESHOLD >= 2)
kvist_data_map_build_index :: proc(node: ^Data_Node) {
    if len(node.entries) < KVIST_DATA_MAP_INDEX_THRESHOLD { return }
    capacity := 4
    for capacity/2 < len(node.entries) { capacity *= 2 }
    node.map_index = make([]int, capacity, node.allocator)
    mask := capacity-1
    for entry, index in node.entries {
        slot := int(kvist_data_hash(entry.key) & u64(mask))
        for node.map_index[slot] != 0 { slot = (slot+1) & mask }
        node.map_index[slot] = index+1
    }
}
kvist_data_map_has_index :: proc "contextless"(value: Data) -> bool {
    // A view may share an indexed node while exposing only some entries.
    return value.kind == .Map && value.node != nil && len(value.node.map_index) > 0 &&
           len(value.payload.entries) == len(value.node.entries) &&
           raw_data(value.payload.entries) == raw_data(value.node.entries)
}
kvist_data_map_find :: proc "contextless"(value, key: Data) -> int {
    if kvist_data_map_has_index(value) {
        mask := len(value.node.map_index)-1
        slot := int(kvist_data_hash(key) & u64(mask))
        for value.node.map_index[slot] != 0 {
            index := value.node.map_index[slot]-1
            if kvist_data_equal(value.payload.entries[index].key, key) { return index }
            slot = (slot+1) & mask
        }
        return -1
    }
    for entry, index in value.payload.entries {
        if kvist_data_equal(entry.key, key) { return index }
    }
    return -1
}
kvist_data_node_aux_allocation :: proc "contextless"(value: Data) -> rawptr {
    if value.kind == .Map { return rawptr(raw_data(value.node.map_index)) }
    return rawptr(raw_data(value.node.text))
}
`
