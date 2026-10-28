package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"

import pbt "pbt:pbt"

data_values_obey_structural_laws :: proc(t: ^pbt.T) -> pbt.Result {
	stats: EDN_Generation_Stats
	left := generated_edn_source(t, &stats)
	right := generated_edn_source(t, &stats)
	request := fmt.tprintf("[%s\n%s\n]", left, right)
	pbt.note(t, request)
	pbt.cover(t, stats.maps > 0, 10, "maps")
	pbt.cover(t, stats.sets > 0, 10, "sets")
	pbt.cover(t, stats.tagged > 0, 10, "tagged")
	pbt.cover(t, stats.special_floats > 0, 5, "special-floats")

	target := os.get_env("KVIST_PBT_DATA_LAWS_TARGET", t.value_allocator)
	if target == "" {
		return pbt.error("KVIST_PBT_DATA_LAWS_TARGET is not set")
	}
	command := [?]string{target}
	result := pbt.process_run_with_options(t, command[:], {
		stdin = request,
		timeout_ms = 1_000,
		max_output_bytes = 16_384,
	})
	if !result.success {
		return edn_process_failure(result, "Data laws")
	}
	if result.stdout != "ok" {
		return pbt.fail(fmt.tprintf("unexpected Data laws output: %q", result.stdout))
	}
	return pbt.pass()
}

data_float_bits_roundtrip :: proc(t: ^pbt.T) -> pbt.Result {
	// A single full-width u64 range overflows this PBT version's range width.
	// Two 32-bit choices cover every bit pattern and remain shrinkable.
	high := pbt.draw(t, pbt.u64_range(0, 0xffff_ffff))
	low := pbt.draw(t, pbt.u64_range(0, 0xffff_ffff))
	bits := (high << 32) | low
	// Bias toward the small exceptional regions as well as the entire f64 range.
	if pbt.draw(t, pbt.boolean()) {
		edges := [?]u64{
			0, 0x8000_0000_0000_0000, 1, 0x8000_0000_0000_0001,
			0x0010_0000_0000_0000, 0x7fef_ffff_ffff_ffff,
			0x7ff0_0000_0000_0000, 0xfff0_0000_0000_0000,
			0x7ff0_0000_0000_0001, 0xfff8_0000_0000_0042,
		}
		bits = edges[pbt.draw(t, pbt.int_range(0, len(edges)-1))]
	}
	number := transmute(f64)bits
	pbt.note(t, fmt.tprintf("bits=%016x value=%g", bits, number))
	pbt.cover(t, math.is_nan(number), 5, "nan")
	pbt.cover(t, math.is_inf(number), 5, "infinity")
	pbt.cover(t, number == 0, 5, "zero")
	pbt.cover(t, number != 0 && math.abs(number) < 2.2250738585072014e-308, 5, "subnormal")
	pbt.cover(t, !math.is_nan(number) && !math.is_inf(number) && math.abs(number) >= 2.2250738585072014e-308, 30, "finite-normal")

	target := os.get_env("KVIST_PBT_DATA_LAWS_TARGET", t.value_allocator)
	if target == "" {
		return pbt.error("KVIST_PBT_DATA_LAWS_TARGET is not set")
	}
	command := [?]string{target, "--float"}
	result := pbt.process_run_with_options(t, command[:], {
		stdin = fmt.tprintf("%d", bits),
		timeout_ms = 1_000,
		max_output_bytes = 16_384,
	})
	if !result.success {
		return edn_process_failure(result, "Data f64 roundtrip")
	}
	if result.stdout != "ok" {
		return pbt.fail(fmt.tprintf("unexpected Data f64 output: %q", result.stdout))
	}
	return pbt.pass()
}

data_hashes_are_process_independent :: proc(t: ^pbt.T) -> pbt.Result {
	stats: EDN_Generation_Stats
	source := generated_edn_source(t, &stats)
	pbt.note(t, source)
	canonical, canonical_ok := run_edn_target(t, source)
	if !canonical_ok { return edn_process_failure(canonical, "hash canonicalization") }
	target := os.get_env("KVIST_PBT_DATA_LAWS_TARGET", t.value_allocator)
	if target == "" { return pbt.error("KVIST_PBT_DATA_LAWS_TARGET is not set") }
	command := [?]string{target, "--hash"}
	first := pbt.process_run_with_options(t, command[:], {stdin = source, timeout_ms = 1_000, max_output_bytes = 128})
	if !first.success { return edn_process_failure(first, "first hash process") }
	second := pbt.process_run_with_options(t, command[:], {stdin = canonical.stdout, timeout_ms = 1_000, max_output_bytes = 128})
	if !second.success { return edn_process_failure(second, "second hash process") }
	if _, ok := strconv.parse_uint(first.stdout, 10); !ok || first.stdout != second.stdout {
		return pbt.fail(fmt.tprintf("structural hashes differ across processes: %q vs %q", first.stdout, second.stdout))
	}
	return pbt.pass()
}
