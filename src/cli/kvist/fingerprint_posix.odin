#+build darwin, linux
package main

import "core:strings"
import "core:sys/posix"

// os.File_Info omits the inode change time. Read it together with size
// and mtime in one stat, including when a tool restored mtime after a write.
posix_file_metadata :: proc(path: string) -> (size, modified, changed: i64, ok: bool) {
    name, err := strings.clone_to_cstring(path)
    if err != nil { return 0, 0, 0, false }
    defer delete(name)
    info: posix.stat_t
    if posix.stat(name, &info) != .OK { return 0, 0, 0, false }
    modified = i64(info.st_mtim.tv_sec) * 1e9 + i64(info.st_mtim.tv_nsec)
    // Whole-second timestamps might not distinguish two nearby writes.
    if info.st_ctim.tv_nsec != 0 {
        changed = i64(info.st_ctim.tv_sec) * 1e9 + i64(info.st_ctim.tv_nsec)
    }
    return i64(info.st_size), modified, changed, true
}
