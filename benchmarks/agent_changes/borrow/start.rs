fn tail_values() -> &'static [isize] {
    let buf = [1, 2, 3];
    let view = &buf[1..];
    view
}
