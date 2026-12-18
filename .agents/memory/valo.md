---
name: valo
description: Design and API decisions for onaz:valo (zero-reflection Valibot-style validation & single-pass parse library)
metadata:
  type: project
---

Decided 2026-12-18 by the owner: build `lib/valo` (`import "onaz:valo"`, `package valo`, commonly aliased to `v`).

## Core Decisions
- **Zero reflection:** no `core:reflect`, no struct tags. Target binding uses Odin `proc` groups (`v.field(key, &struct.member, ...)` with compile-time `where intrinsics.type_is_*`), plus pure-data constructors (`v.str`, `v.i32`, `v.i64`, `v.u32`, `v.u64`, `v.f32`, `v.f64`, `v.bool`, `v.array_*`, `v.object`) when no struct target is needed.
- **Valibot-style left-to-right pipe:** Odin resolves implicit `.Enum` selectors directly inside each type's step `union` (`Str_Step`, `Int_Step`, `Uint_Step`, `Float_Step`, `Bool_Step`, `*_Array_Step`), eliminating prefix noise on common steps (`.Required`, `.Trim`, `.Lower`, `.Email`, `.Positive`, `.Finite`, `.Must_Be_True`). Steps copy into a small inline array inside `Field` so `[?]v.Field` lives on the stack with zero heap allocation and no dangling variadic slice pointers.
- **Custom error messages:** trailing `msg := ""` on parameterized steps (`v.min`, `v.max`, `v.range`, `v.one_of`, `v.check`), universal `v.msg("...")` attached to the previous step (plus common shortcuts `v.required(...)`, `v.email(...)`, `v.url(...)`, `v.uuid(...)`), `v.type_msg("...")` for type mismatches, and `Options.format_msg` callback for global/i18n overrides.
- **Single-pass streaming:** `v.parse_json` / `v.validate_json` stream directly over `onaz:encoding/njson` `Cursor` (zero DOM, forward-only single pass, `seen` bitmask for defaults/required). Supports `.Collect_All` (default), `.Fail_Fast` (abort immediately on first error), `.Strict` (reject unknown fields), and `.Coerce` (opt-in).
- **Three-layer performance architecture:**
  - Layer 0: pure zero-alloc primitive checks/transforms/narrowing (`is_email`, `is_uuid`, `is_url`, `is_ipv4`, `is_ipv6`, `is_date_iso`, `is_rfc3339`, `is_slug`, `is_semver`, `trim`, `to_lower_into`, `narrow_*`).
  - Layer 1: zero-alloc sans-I/O engine (`parse_json_into`, `validate_into`, `run_*_pipe`, caller-owned `issues` and `scratch` buffers, WASM-safe).
  - Layer 2: allocator-backed ergonomics (`parse_json`, `parse_kv`, `validate`) + OS-thread (`core:thread`) multicore batch driver (`v.Pool` + benchmark-calibrated auto-threshold fallback to single-core when batches are small; isolated under `#+build !js, !freestanding`).
- **Benchmark goal:** beat best-in-class validation libraries on both single-core and multicore (measured via `tools/bench_valo` in release mode `-o:speed -lto:thin`).
