package kvist

import "core:fmt"
import "core:os"
import "core:strings"

Macro_File_Dependency :: struct {
    path: string,
    content_hash: u64,
}

// Expansion runs synchronously, including macros imported from other packages.
// Scope this to the whole compilation, just like macro_eval_anchor_path is
// scoped to each expansion. The compiler's temporary arena owns these records.
@(thread_local)
macro_file_reads: ^[dynamic]Macro_File_Dependency

record_macro_file_read :: proc(path: string, data: []byte) {
    if macro_file_reads == nil {
        return
    }
    // Keep the path used to open the file. Resolving a symlink to its target
    // here would hide a subsequent change of target from cache validation.
    absolute := path
    if !os.is_absolute_path(path) {
        cwd, err := os.get_working_directory(context.allocator)
        if err == nil {
            absolute = fmt.aprintf("%s/%s", cwd, path)
        } else {
            // A non-absolute record will never pass persistent validation.
            absolute = ""
        }
    }
    // Hash the bytes actually consumed, even if the file changes before
    // publication. Conflicting reads of one path can never both validate.
    hash := package_artifact_hash_update(14695981039346656037, data)
    for record in macro_file_reads^ {
        if record.path == absolute && record.content_hash == hash {
            return
        }
    }
    append(macro_file_reads, Macro_File_Dependency{strings.clone(absolute), hash})
}

copy_macro_file_reads :: proc(out: ^[dynamic]Macro_File_Dependency, reads: []Macro_File_Dependency) {
    if out != nil {
        for read in reads {
            append(out, Macro_File_Dependency{strings.clone(read.path), read.content_hash})
        }
    }
}

delete_macro_file_reads :: proc(reads: ^[dynamic]Macro_File_Dependency) {
    for read in reads^ {
        delete(read.path)
    }
    delete(reads^)
    reads^ = nil
}
