struct Invoice {
    amount: isize,
    paid: bool,
}

fn paid_total(rows: &[Invoice], minimum: isize) -> isize {
    rows.iter()
        .filter(|row| row.paid && row.amount >= minimum)
        .map(|row| row.amount)
        .sum()
}
