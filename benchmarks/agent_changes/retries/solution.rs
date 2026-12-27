fn retry_delays(seconds: &[isize]) -> Option<Vec<isize>> {
    seconds
        .iter()
        .map(|n| (0..=3600).contains(n).then(|| n * 1000))
        .collect()
}
