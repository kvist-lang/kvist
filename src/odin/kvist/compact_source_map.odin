package kvist

import "core:strings"

// Both package caches store eight integers per mapping, with one path table
// per generated file. Expanded entries own their paths independently.
COMPACT_SOURCE_MAP_STRIDE :: 8

Compact_Source_Map :: struct {
    paths:  [dynamic]string,
    values: [dynamic]i64,
}

delete_compact_source_map :: proc(source_map: ^Compact_Source_Map) {
    delete_string_slice(&source_map.paths)
    delete(source_map.values)
    source_map^ = {}
}

compact_source_map :: proc(entries: []Source_Map_Entry) -> Compact_Source_Map {
    compact := Compact_Source_Map{}
    reserve(&compact.values, len(entries)*COMPACT_SOURCE_MAP_STRIDE)
    for entry in entries {
        path_index := -1
        for path, idx in compact.paths {
            if path == entry.source_path {
                path_index = idx
                break
            }
        }
        if path_index < 0 {
            path_index = len(compact.paths)
            append(&compact.paths, strings.clone(entry.source_path))
        }
        append(
            &compact.values,
            i64(entry.generated_start_line),
            i64(entry.generated_end_line),
            i64(entry.generated_start_column),
            i64(entry.generated_end_column),
            i64(entry.source_span.source),
            i64(entry.source_span.start),
            i64(entry.source_span.end),
            i64(path_index),
        )
    }
    return compact
}

expand_compact_source_map :: proc(
    compact: Compact_Source_Map,
) -> (entries: [dynamic]Source_Map_Entry, ok: bool) {
    if len(compact.values)%COMPACT_SOURCE_MAP_STRIDE != 0 {
        return nil, false
    }
    reserve(&entries, len(compact.values)/COMPACT_SOURCE_MAP_STRIDE)
    for offset := 0; offset < len(compact.values); offset += COMPACT_SOURCE_MAP_STRIDE {
        path_index := compact.values[offset+7]
        source := compact.values[offset+4]
        if path_index < 0 || path_index >= i64(len(compact.paths)) ||
           (source != i64(Source_Kind.File) && source != i64(Source_Kind.Eval)) {
            source_map_slice_delete(entries)
            return nil, false
        }
        append(&entries, Source_Map_Entry{
            generated_start_line = int(compact.values[offset]),
            generated_end_line = int(compact.values[offset+1]),
            generated_start_column = int(compact.values[offset+2]),
            generated_end_column = int(compact.values[offset+3]),
            source_span = Span{
                source = Source_Kind(source),
                start = int(compact.values[offset+5]),
                end = int(compact.values[offset+6]),
            },
            source_path = strings.clone(compact.paths[path_index]),
        })
    }
    return entries, true
}
