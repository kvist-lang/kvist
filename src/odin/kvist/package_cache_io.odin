package kvist

import "core:os"

// Length-prefixed fields keep this compiler-private format independent
// of pointers and struct padding. The filename binds a snapshot to its
// expected inputs, and the compiler fingerprint isolates format changes.
cache_bytes_checksum :: proc(data: []byte, path: string) -> [8]byte {
    _, name := os.split_path(path)
    hash := package_artifact_hash_text(14695981039346656037, name)
    return transmute([8]byte)u64le(package_artifact_hash_update(hash, data))
}

Cache_Writer :: struct {
    data: [dynamic]byte,
    failed: bool,
}

cache_write_size :: proc(w: ^Cache_Writer, size: int) {
    if size < 0 || u64(size) > 0x7fffffff { w.failed = true; return }
    bytes := transmute([4]byte)u32le(size)
    append(&w.data, ..bytes[:])
}

cache_write_text :: proc(w: ^Cache_Writer, value: string) {
    cache_write_size(w, len(value))
    append(&w.data, ..transmute([]byte)value)
}

Cache_Reader :: struct {
    data: []byte,
}

cache_read_size :: proc(r: ^Cache_Reader) -> (int, bool) {
    if len(r.data) < 4 { return 0, false }
    bytes: [4]byte
    copy(bytes[:], r.data[:4])
    r.data = r.data[4:]
    n := transmute(u32le)bytes
    return int(n), n <= 0x7fffffff
}

cache_read_text :: proc(r: ^Cache_Reader) -> (value: string, ok: bool) {
    n := cache_read_size(r) or_return
    if n > len(r.data) { return "", false }
    text := string(r.data[:n])
    r.data = r.data[n:]
    return text, true
}

cache_write_packet :: proc(w: ^Cache_Writer, path: string) {
    if w.failed { return }
    checksum := cache_bytes_checksum(w.data[:], path)
    append(&w.data, ..checksum[:])
    publish_package_cache_bytes(path, w.data[:])
}

cache_read_packet :: proc(bytes: []byte, path: string) -> (r: Cache_Reader, ok: bool) {
    if len(bytes) < 8 { return }
    r.data = bytes[:len(bytes)-8]
    checksum: [8]byte
    copy(checksum[:], bytes[len(r.data):])
    ok = checksum == cache_bytes_checksum(r.data, path)
    return
}
