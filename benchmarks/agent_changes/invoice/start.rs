struct Invoice {
    amount: isize,
    paid: bool,
}

fn paid_total(rows: &[Invoice]) -> isize {
    rows.iter().filter(|row| row.paid).map(|row| row.amount).sum()
}
