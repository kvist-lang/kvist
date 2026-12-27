package kvist_repl_plan

integer_digit :: proc(ch: u8) -> (u64, bool) {
    if ch >= '0' && ch <= '9' {
        return u64(ch-'0'), true
    }
    if ch >= 'a' && ch <= 'f' {
        return u64(ch-'a'+10), true
    }
    if ch >= 'A' && ch <= 'F' {
        return u64(ch-'A'+10), true
    }
    return 0, false
}

// Odin's strconv.parse_int can narrow an i64 to int without reporting
// overflow. Check the destination range before conversion on every host.
parse_signed :: proc(text: string, $T: typeid) -> (T, bool) where T == int || T == i64 || T == i32 {
    if text == "" {
        return 0, false
    }
    index := 0
    negative := false
    if text[index] == '+' || text[index] == '-' {
        negative = text[index] == '-'
        index += 1
        if index >= len(text) {
            return 0, false
        }
    }
    base: u64 = 10
    if index+2 < len(text) && text[index] == '0' {
        switch text[index+1] {
        case 'b': base = 2
        case 'o': base = 8
        case 'd': base = 10
        case 'z': base = 12
        case 'x': base = 16
        case:
        }
        if base != 10 || text[index+1] == 'd' {
            index += 2
        }
    }
    limit := u64(max(T))
    if negative {
        limit += 1
    }
    magnitude: u64
    saw_digit := false
    for index < len(text) {
        ch := text[index]
        index += 1
        if ch == '_' {
            if !saw_digit || index >= len(text) {
                return 0, false
            }
            next_digit, next_ok := integer_digit(text[index])
            if !next_ok || next_digit >= base {
                return 0, false
            }
            continue
        }
        digit, digit_ok := integer_digit(ch)
        if !digit_ok || digit >= base ||
           magnitude > (limit-digit)/base {
            return 0, false
        }
        magnitude = magnitude*base+digit
        saw_digit = true
    }
    if !saw_digit {
        return 0, false
    }
    if negative {
        if magnitude == u64(max(T))+1 {
            return min(T), true
        }
        return -T(magnitude), true
    }
    return T(magnitude), true
}
