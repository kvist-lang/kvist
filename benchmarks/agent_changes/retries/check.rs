#[test]
fn validate_batch() {
    assert_eq!(retry_delays(&[2, 0, 3600, 2]), Some(vec![2000, 0, 3600000, 2000]));
    assert_eq!(retry_delays(&[]), Some(vec![]));
    for invalid in [-1, 3601] {
        assert_eq!(retry_delays(&[invalid, 2]), None);
        assert_eq!(retry_delays(&[3, 4, invalid, 5]), None);
    }
}
