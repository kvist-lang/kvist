#[test]
fn independent_results() {
    let mut left = tail_values();
    let right = tail_values();
    assert_eq!(left, [2, 3]);
    left[0] = 9;
    assert_eq!(right, [2, 3]);
}
