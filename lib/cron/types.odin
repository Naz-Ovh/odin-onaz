package cron

// onaz:cron is a pure, WASM-safe, zero-allocation 5/6-field cron parser
// and bitmask scheduler. All state lives in Schedule (32 bytes on
// 64-bit) and searches advance with count_trailing_zeros jumps over
// integer bitsets. No proc allocates and no non-test file touches an
// OS API. See README.md for syntax and matching rules.

Error :: enum u8 {
	None,
	Empty,
	Invalid_Field_Count,
	Invalid_Number,
	Out_Of_Range,
	Invalid_Range,
	Invalid_Step,
	Invalid_Macro,
	No_Match,
}

Date_Time :: struct {
	year:   i32,
	month:  u8,
	day:    u8,
	hour:   u8,
	minute: u8,
	second: u8,
	dow:    u8,
}

// Schedule holds one parsed expression as integer bitmasks. 5-field
// expressions set only seconds bit 0. Zero value is valid: it matches
// nothing and every search returns No_Match.
Schedule :: struct {
	seconds:  u64,
	minutes:  u64,
	hours:    u32,
	dom:      u32,
	months:   u16,
	dow:      u8,
	dom_star: bool,
	dow_star: bool,
}

FULL_SECONDS :: u64(0x0FFF_FFFF_FFFF_FFFF) // bits 0..59
FULL_MINUTES :: u64(0x0FFF_FFFF_FFFF_FFFF) // bits 0..59
FULL_HOURS :: u32(0x00FF_FFFF) // bits 0..23
FULL_DOM :: u32(0xFFFF_FFFE) // bits 1..31
FULL_MONTHS :: u16(0x1FFE) // bits 1..12
FULL_DOW :: u8(0x7F) // bits 0..6

I64_MIN :: i64(-9223372036854775807 - 1)
I64_MAX :: i64(9223372036854775807)
