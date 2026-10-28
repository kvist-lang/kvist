package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

import pbt "pbt:pbt"

EDN_Reader_Limits :: struct {
	input, depth, collection, token: int,
	tags: bool,
}

edn_reader_default_limits :: proc() -> EDN_Reader_Limits {
	return {input = 1_048_576, depth = 128, collection = 65_536, token = 65_536, tags = true}
}

EDN_Reader_Observation :: struct {
	ok: bool,
	message: string,
	offset, line, column, excerpt_column, excerpt_bytes: int,
	related: bool,
	related_offset, related_line, related_column: int,
	related_excerpt_column, related_excerpt_bytes: int,
	form_bytes, related_form_bytes: int,
}

run_edn_reader :: proc(t: ^pbt.T, input: string, limits: EDN_Reader_Limits) -> (EDN_Reader_Observation, pbt.Result, bool) {
	target := os.get_env("KVIST_PBT_EDN_READER_TARGET", t.value_allocator)
	if target == "" {
		return {}, pbt.error("KVIST_PBT_EDN_READER_TARGET is not set"), false
	}
	command := [?]string{target, fmt.tprintf("%d", limits.input), fmt.tprintf("%d", limits.depth),
		fmt.tprintf("%d", limits.collection), fmt.tprintf("%d", limits.token), "1" if limits.tags else "0"}
	pbt.note(t, fmt.tprintf("input=%q limits=%v", input, limits))
	process := pbt.process_run_with_options(t, command[:], {
		stdin = input,
		timeout_ms = 1_000,
		max_output_bytes = 16_384,
	})
	if !process.success {
		return {}, edn_process_failure(process, "EDN reader"), false
	}
	parts := strings.split(process.stdout, "\t", t.value_allocator)
	if len(parts) != 16 || parts[15] != "done" {
		return {}, pbt.fail(fmt.tprintf("invalid reader observation: %q", process.stdout)), false
	}
	values: [15]int
	for part, index in parts[:15] {
		if index == 1 { continue }
		value, ok := strconv.parse_int(part, 10)
		if !ok { return {}, pbt.fail("non-integer reader observation"), false }
		values[index] = value
	}
	return {
		ok = values[0] == 1, message = parts[1], offset = values[2], line = values[3], column = values[4],
		excerpt_column = values[5], excerpt_bytes = values[6], related = values[7] == 1,
		related_offset = values[8], related_line = values[9], related_column = values[10],
		related_excerpt_column = values[11], related_excerpt_bytes = values[12],
		form_bytes = values[13], related_form_bytes = values[14],
	}, pbt.pass(), true
}

// Independent position model: decode code points rather than inspecting UTF-8
// continuation bytes as the reader does. CRLF and bare CR both end a line.
edn_expected_position :: proc(input: string, offset: int) -> (line, column: int) {
	line, column = 1, 1
	for index := 0; index < offset; {
		if input[index] == '\r' {
			index += 1
			if index < offset && input[index] == '\n' { index += 1 }
			line += 1
			column = 1
		} else if input[index] == '\n' {
			index += 1
			line += 1
			column = 1
		} else {
			_, width := utf8.decode_rune_in_string(input[index:])
			index += max(1, width)
			column += 1
		}
	}
	return
}

edn_observation_is_bounded :: proc(input: string, observation: EDN_Reader_Observation, check_position := true) -> pbt.Result {
	if observation.ok { return pbt.pass() }
	if observation.message == "" || observation.offset < 0 || observation.offset > len(input) ||
	   observation.line < 1 || observation.column < 1 || observation.excerpt_column < 1 ||
	   observation.excerpt_column > observation.column || observation.excerpt_bytes > 160 || observation.form_bytes > 160 {
		return pbt.fail(fmt.tprintf("unbounded error: %v", observation))
	}
	if check_position {
		line, column := edn_expected_position(input, observation.offset)
		if observation.line != line || observation.column != column {
			return pbt.fail(fmt.tprintf("position mismatch: expected=%d:%d actual=%d:%d at=%d", line, column, observation.line, observation.column, observation.offset))
		}
	}
	if observation.related {
		line, column := edn_expected_position(input, observation.related_offset)
		if observation.related_offset < 0 || observation.related_offset >= observation.offset ||
		   observation.related_line != line || observation.related_column != column ||
		   observation.related_excerpt_column < 1 || observation.related_excerpt_column > column ||
		   observation.related_excerpt_bytes > 160 || observation.related_form_bytes > 160 {
			return pbt.fail(fmt.tprintf("invalid related definition: %v", observation))
		}
	}
	return pbt.pass()
}

edn_limits_are_inclusive :: proc(t: ^pbt.T) -> pbt.Result {
	kind := pbt.draw(t, pbt.int_range(0, 4))
	limits := edn_reader_default_limits()
	input, message := "", ""
	expected_ok := true
	expected_offset := 0
	switch kind {
	case 0:
		stats: EDN_Generation_Stats
		input = generated_edn_source(t, &stats)
		limits.input = pbt.draw(t, pbt.int_range(0, len(input)+1))
		expected_ok = len(input) <= limits.input
		message = "maximum input size exceeded"
	case 1:
		nesting := pbt.draw(t, pbt.int_range(0, 24))
		tagged := pbt.draw(t, pbt.boolean())
		prefix := "#t " if tagged else "["
		input = fmt.tprintf("%s1%s", strings.repeat(prefix, nesting, t.value_allocator), "" if tagged else strings.repeat("]", nesting, t.value_allocator))
		limits.depth = pbt.draw(t, pbt.int_range(0, nesting+2))
		expected_ok = limits.depth >= nesting+1
		expected_offset = limits.depth * len(prefix)
		message = "maximum nesting depth exceeded"
	case 2:
		n := pbt.draw(t, pbt.int_range(0, 20))
		limits.collection = pbt.draw(t, pbt.int_range(0, 21))
		style := pbt.draw(t, pbt.int_range(0, 3))
		opens := [?]string{"[", "(", "#{", "{"}
		closes := [?]string{"]", ")", "}", "}"}
		builder: strings.Builder
		strings.builder_init(&builder, t.value_allocator)
		strings.write_string(&builder, opens[style])
		for index in 0..<n {
			if index > 0 { strings.write_byte(&builder, ' ') }
			if index == limits.collection { expected_offset = strings.builder_len(builder) }
			if style == 3 { fmt.sbprintf(&builder, ":k%d ", index) }
			strings.write_byte(&builder, '0')
		}
		strings.write_string(&builder, closes[style])
		input = strings.to_string(builder)
		expected_ok = n <= limits.collection
		message = "maximum collection size exceeded"
	case 3:
		n := pbt.draw(t, pbt.int_range(1, 20))
		style := pbt.draw(t, pbt.int_range(0, 4))
		body := strings.repeat("a", n, t.value_allocator)
		start, token_bytes := 0, n
		switch style {
		case 0: input = body
		case 1: input = fmt.tprintf(":%s", body); token_bytes += 1
		case 2: input = fmt.tprintf("\"%s\"", body); start = 1
		case 3: input = fmt.tprintf("#%s 0", body); start = 1
		case 4:
			input = fmt.tprintf("\"%s\"", strings.repeat("\\n", n, t.value_allocator))
			start, token_bytes = 1, n*2
		}
		limits.token = pbt.draw(t, pbt.int_range(0, token_bytes+1))
		expected_ok = token_bytes <= limits.token
		expected_offset = start + limits.token
		message = "maximum token size exceeded"
	case 4:
		limits.tags = pbt.draw(t, pbt.boolean())
		input = "#app/id {:id 1}"
		expected_ok = limits.tags
		message = "tagged literals are disabled"
	}
	pbt.cover(t, kind == 0, 10, "input-limit")
	pbt.cover(t, kind == 1, 10, "depth-limit")
	pbt.cover(t, kind == 2, 10, "collection-limit")
	pbt.cover(t, kind == 3, 10, "token-limit")
	pbt.cover(t, kind == 4, 10, "tag-policy")
	pbt.cover(t, expected_ok, 20, "accepted")
	pbt.cover(t, !expected_ok, 30, "rejected")
	observation, failure, ok := run_edn_reader(t, input, limits)
	if !ok { return failure }
	if observation.ok != expected_ok || (!expected_ok && (observation.message != message || observation.offset != expected_offset)) {
		return pbt.fail(fmt.tprintf("limit mismatch: expected_ok=%t message=%q offset=%d actual=%v", expected_ok, message, expected_offset, observation))
	}
	return edn_observation_is_bounded(input, observation)
}

edn_corruptions_report_exact_positions :: proc(t: ^pbt.T) -> pbt.Result {
	stats: EDN_Generation_Stats
	source := generated_edn_source(t, &stats)
	layouts := [?]string{"", "\n  ", "; blåbær\r\n\t", "; α\r  "}
	layout := layouts[pbt.draw(t, pbt.int_range(0, len(layouts)-1))]
	kind := pbt.draw(t, pbt.int_range(0, 4))
	input, message := "", ""
	expected_offset, related_offset := 0, -1
	switch kind {
	case 0:
		input = fmt.tprintf("%s]", layout)
		message, expected_offset = "unexpected closing delimiter", len(layout)
	case 1:
		input = fmt.tprintf("%s[%s", layout, source)
		message, expected_offset = "unterminated collection", len(input)
	case 2:
		input = fmt.tprintf("%s%s%s", layout, "{:key ", source)
		message, expected_offset = "unterminated map", len(input)
	case 3:
		input = fmt.tprintf("%s%s\n]", layout, source)
		message, expected_offset = "trailing EDN input", len(input)-1
	case 4:
		input = fmt.tprintf("%s%s%s%s%s%s", layout, "{\n ", source, " 1\n ", source, " 2\n}")
		message = "duplicate map key"
		related_offset = len(layout)+3
		expected_offset = related_offset+len(source)+4
	}
	pbt.cover(t, kind == 4, 10, "duplicate-structural-key")
	pbt.cover(t, len(layout) > 0, 40, "layout")
	observation, failure, ok := run_edn_reader(t, input, edn_reader_default_limits())
	if !ok { return failure }
	if observation.ok || observation.message != message || observation.offset != expected_offset ||
	   observation.related != (related_offset >= 0) || (related_offset >= 0 && observation.related_offset != related_offset) {
		return pbt.fail(fmt.tprintf("diagnostic mismatch: expected=%q offset=%d related=%d actual=%v", message, expected_offset, related_offset, observation))
	}
	return edn_observation_is_bounded(input, observation)
}

edn_arbitrary_bytes_fail_within_limits :: proc(t: ^pbt.T) -> pbt.Result {
	n := pbt.draw(t, pbt.int_range(0, 256))
	input := make([]byte, n, t.value_allocator)
	alphabet := "[]{}()#\"\\;:\n\r\t abcxyz0123456789"
	for &ch in input {
		if pbt.draw(t, pbt.int_range(0, 3)) == 0 {
			ch = pbt.draw(t, pbt.byte_range())
		} else {
			ch = alphabet[pbt.draw(t, pbt.int_range(0, len(alphabet)-1))]
		}
	}
	observation, failure, ok := run_edn_reader(t, string(input), {input = 128, depth = 8, collection = 16, token = 32})
	if !ok { return failure }
	// Invalid UTF-8 has no Unicode position promise; offsets and diagnostic
	// sizes must still be bounded, and the process must finish without a crash.
	return edn_observation_is_bounded(string(input), observation, false)
}
