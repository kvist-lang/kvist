fn retry_delays(seconds: &[isize]) -> Option<Vec<isize>> {
    Some(seconds.iter().map(|n| n * 1000).collect())
}
