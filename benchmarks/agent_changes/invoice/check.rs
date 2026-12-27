#[test]
fn totals() {
    let invoice = |amount, paid| Invoice { amount, paid };
    let rows = [invoice(120, true), invoice(150, false), invoice(45, true)];
    assert_eq!(0, paid_total(&[], 0));
    assert_eq!(0, paid_total(&rows, 121));
    assert_eq!(120, paid_total(&rows, 120));
    assert_eq!(165, paid_total(&rows, 45));
    assert_eq!(120, paid_total(&rows, 46));
    assert_eq!(-3, paid_total(&[invoice(-3, true), invoice(-4, true)], -3));
}
