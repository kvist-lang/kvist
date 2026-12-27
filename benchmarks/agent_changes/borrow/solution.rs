fn tail_values() -> Vec<isize> {
    let buf = [1, 2, 3];
    let view = &buf[1..];
    view.to_vec()
}
