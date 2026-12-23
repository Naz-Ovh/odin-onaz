package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"

Finding_Kind :: enum {
	Jump,
	Div,
	Indexed,
}

kind_name :: proc(kind: Finding_Kind) -> string {
	switch kind {
	case .Jump:
		return "conditional jump"
	case .Div:
		return "variable-latency div"
	case .Indexed:
		return "indexed memory access"
	}
	return "instruction"
}

Instr :: struct {
	addr:     u64,
	mnemonic: string,
	args:     string,
}

Proc_Asm :: struct {
	info:   Proc_Info,
	found:  bool,
	instrs: [dynamic]Instr,
}

Finding :: struct {
	proc_idx: int,
	kind:     Finding_Kind,
	addr:     u64,
	mnemonic: string,
	args:     string,
	allowed:  bool,
	reason:   string,
}

symbol_parts :: proc(sym: string) -> (short: string, ok: bool) {
	prefix := "nsecp256k1::"
	if !strings.has_prefix(sym, prefix) {
		return "", false
	}
	rest := sym[len(prefix):]
	if strings.has_prefix(rest, "[") {
		close := strings.index(rest, "]::")
		if close < 0 {
			return "", false
		}
		rest = rest[close + 3:]
	}
	return rest, true
}

find_proc_idx_from_symbol :: proc(procs: []Proc_Info, sym: string) -> int {
	short, ok := symbol_parts(sym)
	if !ok {
		return -1
	}
	for p, idx in procs {
		if short == p.name {
			return idx
		}
		if strings.has_prefix(short, p.name) && len(short) > len(p.name) {
			next := short[len(p.name)]
			if next == '.' || next == '$' {
				return idx
			}
		}
	}
	return -1
}

proc_index_by_name :: proc(procs: []Proc_Info, name: string) -> int {
	for p, idx in procs {
		if p.name == name {
			return idx
		}
	}
	return -1
}

is_cond_jump :: proc(mnemonic: string) -> bool {
	if len(mnemonic) > 1 && mnemonic[0] == 'j' && !strings.has_prefix(mnemonic, "jmp") {
		return true
	}
	return mnemonic == "loop" || mnemonic == "loope" || mnemonic == "loopne"
}

is_div_insn :: proc(mnemonic: string) -> bool {
	return strings.has_prefix(mnemonic, "div") || strings.has_prefix(mnemonic, "idiv")
}

has_indexed_mem :: proc(mnemonic, args: string) -> bool {
	if strings.has_prefix(mnemonic, "nop") || strings.has_prefix(mnemonic, "data") {
		return false
	}
	if mnemonic == "cs" || mnemonic == "lea" {
		return false
	}
	i := 0
	for i < len(args) {
		if args[i] == '(' {
			j := i + 1
			for j < len(args) && args[j] != ')' {
				j += 1
			}
			if j < len(args) {
				inside := args[i + 1:j]
				if strings.index_byte(inside, ',') >= 0 {
					return true
				}
				i = j + 1
				continue
			}
		}
		i += 1
	}
	return false
}

split_mnemonic :: proc(body: string) -> (mnemonic, args: string) {
	cut := -1
	for i in 0 ..< len(body) {
		if body[i] == ' ' || body[i] == '\t' {
			cut = i
			break
		}
	}
	if cut < 0 {
		return body, ""
	}
	mnemonic = body[:cut]
	args = strings.trim_space(body[cut:])
	if hash := strings.index_byte(args, '#'); hash >= 0 {
		args = strings.trim_space(args[:hash])
	}
	return mnemonic, args
}

parse_objdump :: proc(objdump_text: string, procs: []Proc_Info) -> []Proc_Asm {
	asms := make([]Proc_Asm, len(procs), context.allocator)
	for p, idx in procs {
		asms[idx].info = p
		asms[idx].instrs = make([dynamic]Instr, context.allocator)
	}
	cur_idx := -1
	rest := objdump_text
	for line in strings.split_lines_iterator(&rest) {
		trimmed := strings.trim_left_space(line)
		if len(trimmed) == 0 {
			continue
		}
		lt := strings.index_byte(trimmed, '<')
		gt := strings.index_byte(trimmed, '>')
		if lt > 0 && gt > lt && strings.index_byte(trimmed[:lt], ':') < 0 && strings.has_suffix(trimmed, ":") {
			sym := trimmed[lt + 1:gt]
			cur_idx = find_proc_idx_from_symbol(procs, sym)
			if cur_idx >= 0 {
				asms[cur_idx].found = true
			}
			continue
		}
		if cur_idx < 0 {
			continue
		}
		colon := strings.index_byte(trimmed, ':')
		if colon <= 0 {
			continue
		}
		addr, addr_ok := strconv.parse_u64(trimmed[:colon], 16)
		if !addr_ok {
			continue
		}
		body := strings.trim_space(trimmed[colon + 1:])
		if len(body) == 0 {
			continue
		}
		mnemonic, args := split_mnemonic(body)
		append(&asms[cur_idx].instrs, Instr{addr = addr, mnemonic = mnemonic, args = args})
	}
	return asms
}

collect_proc_findings :: proc(findings: ^[dynamic]Finding, proc_idx: int, proc_asm: ^Proc_Asm) {
	for ins in proc_asm.instrs {
		if is_cond_jump(ins.mnemonic) {
			append(findings, Finding{
				proc_idx = proc_idx,
				kind = .Jump,
				addr = ins.addr,
				mnemonic = ins.mnemonic,
				args = ins.args,
			})
		}
		if is_div_insn(ins.mnemonic) {
			append(findings, Finding{
				proc_idx = proc_idx,
				kind = .Div,
				addr = ins.addr,
				mnemonic = ins.mnemonic,
				args = ins.args,
			})
		}
		if has_indexed_mem(ins.mnemonic, ins.args) {
			append(findings, Finding{
				proc_idx = proc_idx,
				kind = .Indexed,
				addr = ins.addr,
				mnemonic = ins.mnemonic,
				args = ins.args,
			})
		}
	}
}

count_findings :: proc(findings: []Finding, proc_idx: int, kind: Finding_Kind) -> int {
	count := 0
	for f in findings {
		if f.proc_idx == proc_idx && f.kind == kind {
			count += 1
		}
	}
	return count
}

expected_count :: proc(entry: Allow_Entry, opt: Opt) -> int {
	if opt == .Speed {
		return entry.speed_count
	}
	return entry.size_count
}

apply_allowlist :: proc(findings: []Finding, procs: []Proc_Info, opt: Opt) {
	for entry in ALLOWLIST {
		p_idx := proc_index_by_name(procs, entry.name)
		if p_idx < 0 {
			continue
		}
		expected := expected_count(entry, opt)
		actual := count_findings(findings, p_idx, entry.kind)
		if expected > 0 && actual == expected {
			for &f in findings {
				if f.proc_idx == p_idx && f.kind == entry.kind {
					f.allowed = true
					f.reason = entry.reason
				}
			}
		}
	}
}

report_allowlist :: proc(opt: Opt) {
	fmt.println("allowlist:")
	for entry in ALLOWLIST {
		expected := expected_count(entry, opt)
		fmt.printfln("  ALLOW %s: %s x%d (%s)", entry.name, kind_name(entry.kind), expected, entry.reason)
	}
}

report_allowlist_mismatches :: proc(findings: []Finding, procs: []Proc_Info, opt: Opt) -> (bad: int) {
	for entry in ALLOWLIST {
		p_idx := proc_index_by_name(procs, entry.name)
		if p_idx < 0 {
			fmt.printfln("  STALE allowlist entry: procedure %s not found", entry.name)
			bad += 1
			continue
		}
		expected := expected_count(entry, opt)
		actual := count_findings(findings, p_idx, entry.kind)
		if actual != expected {
			fmt.printfln("  MISMATCH allowlist %s %s: expected %d, saw %d", entry.name, kind_name(entry.kind), expected, actual)
			bad += 1
		}
	}
	return bad
}

count_proc_findings :: proc(findings: []Finding, proc_idx: int) -> int {
	count := 0
	for f in findings {
		if f.proc_idx == proc_idx {
			count += 1
		}
	}
	return count
}

report_public_list :: proc(
	procs: []Proc_Info,
	findings: []Finding,
	found: []Proc_Asm,
) -> (bad: int) {
	fmt.println("public-data list (verification-only, variable time on public data):")
	for entry in PUBLIC_PROCEDURES {
		p_idx := proc_index_by_name(procs, entry.name)
		if p_idx < 0 {
			fmt.printfln("  STALE public entry: procedure %s not found", entry.name)
			bad += 1
			continue
		}
		if !found[p_idx].found {
			fmt.printfln("  MISSING public symbol: %s (%s:%d)", entry.name, procs[p_idx].file, procs[p_idx].line)
			bad += 1
			continue
		}
		flags := count_proc_findings(findings, p_idx)
		fmt.printfln("  PUBLIC %s: %d flagged instructions allowed (%s)", entry.name, flags, entry.reason)
	}
	return bad
}

print_symbol_names :: proc(procs: []Proc_Info, class: Proc_Class, found: []Proc_Asm) -> string {
	builder := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&builder)
	first := true
	for p, idx in procs {
		if proc_class(p) != class {
			continue
		}
		if !found[idx].found {
			continue
		}
		if !first {
			fmt.sbprintf(&builder, " ")
		}
		first = false
		fmt.sbprintf(&builder, "%s", p.name)
	}
	return strings.clone(strings.to_string(builder), context.allocator)
}

report_flagged :: proc(findings: []Finding, procs: []Proc_Info) -> (bad: int) {
	bad = 0
	fmt.printfln("flagged instructions (%d):", len(findings))
	for f in findings {
		p := procs[f.proc_idx]
		status := "FINDING"
		if f.allowed {
			status = "allowed"
		} else {
			bad += 1
		}
		fmt.printfln("  [%s] %s (%s:%d) @ 0x%x: %s %s", status, p.name, p.file, p.line, f.addr, f.mnemonic, f.args)
	}
	return bad
}

reachable_branch_check :: proc(asms: []Proc_Asm, procs: []Proc_Info) -> bool {
	start := proc_index_by_name(procs, "sc_inverse_var")
	if start < 0 {
		fmt.printfln("[self-check] asm control sc_inverse_var: FAIL (procedure not found)")
		return false
	}
	visited := make([]bool, len(procs), context.allocator)
	defer delete(visited)
	queue := make([dynamic]int, context.allocator)
	defer delete(queue)
	append(&queue, start)
	visited[start] = true
	branch_count := 0
	var_branch_count := 0
	names := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&names)
	for head := 0; head < len(queue); head += 1 {
		p_idx := queue[head]
		if head > 0 {
			fmt.sbprintf(&names, ",")
		}
		fmt.sbprintf(&names, "%s", procs[p_idx].name)
		for ins in asms[p_idx].instrs {
			if is_cond_jump(ins.mnemonic) || is_div_insn(ins.mnemonic) {
				branch_count += 1
				if procs[p_idx].is_var {
					var_branch_count += 1
				}
			}
			if strings.has_prefix(ins.mnemonic, "call") {
				lt := strings.index_byte(ins.args, '<')
				gt := strings.index_byte(ins.args, '>')
				if lt >= 0 && gt > lt {
					target := find_proc_idx_from_symbol(procs, ins.args[lt + 1:gt])
					if target >= 0 && !visited[target] {
						visited[target] = true
						append(&queue, target)
					}
				}
			}
		}
	}
	if branch_count > 0 && var_branch_count > 0 {
		fmt.printfln(
			"[self-check] asm control sc_inverse_var: branching (%d conditional jumps reachable, %d in _var procedures via %s)",
			branch_count,
			var_branch_count,
			strings.to_string(names),
		)
		return true
	}
	fmt.printfln("[self-check] asm control sc_inverse_var: FAIL (no variable-time conditional jump reachable)")
	return false
}

run_asm_check :: proc(opt: Opt) -> int {
	fmt.printfln("== asm check (opt=%s, default microarch) ==", opt_name(opt))
	work_dir, work_ok := make_work_dir()
	if !work_ok {
		return 1
	}
	defer _ = os.remove_all(work_dir)
	probe, pkg_dir, prep_ok := prepare_probe_package(work_dir)
	if !prep_ok {
		return 1
	}
	obj_path, join_ok := join_path(work_dir, "nsecp256k1.o")
	if !join_ok {
		return 1
	}
	out_flag := fmt.tprintf("-out:%s", obj_path)
	build_cmd := []string{
		"odin",
		"build",
		pkg_dir,
		"-collection:onaz=lib",
		"-build-mode:object",
		opt_flag(opt),
		out_flag,
	}
	build_out, build_ok := run_command(build_cmd)
	if !build_ok {
		return 1
	}
	if build_out != nil {
		delete(build_out)
	}
	obj_out, obj_ok := run_command([]string{"objdump", "-d", "--no-show-raw-insn", obj_path})
	if !obj_ok {
		return 1
	}
	defer delete(obj_out)
	asms := parse_objdump(string(obj_out), probe.items)
	findings := make([dynamic]Finding, context.allocator)
	defer delete(findings)
	public_findings := make([dynamic]Finding, context.allocator)
	defer delete(public_findings)
	missing := 0
	ct_total := 0
	ct_found := 0
	var_total := 0
	var_found := 0
	public_total := 0
	public_found := 0
	for p, idx in probe.items {
		switch proc_class(p) {
		case .Variable_Time:
			var_total += 1
			if asms[idx].found {
				var_found += 1
			} else {
				fmt.printfln("MISSING symbol for _var control %s (%s:%d)", p.name, p.file, p.line)
			}
			continue
		case .Public:
			public_total += 1
			if !asms[idx].found {
				missing += 1
				fmt.printfln("MISSING symbol for public procedure %s (%s:%d)", p.name, p.file, p.line)
			} else {
				public_found += 1
				collect_proc_findings(&public_findings, idx, &asms[idx])
			}
			continue
		case .Constant_Time:
		}
		ct_total += 1
		if !asms[idx].found {
			missing += 1
			fmt.printfln("MISSING symbol for constant-time procedure %s (%s:%d)", p.name, p.file, p.line)
			continue
		}
		ct_found += 1
		collect_proc_findings(&findings, idx, &asms[idx])
	}
	apply_allowlist(findings[:], probe.items, opt)
	ct_names := print_symbol_names(probe.items, .Constant_Time, asms)
	defer delete(ct_names)
	var_names := print_symbol_names(probe.items, .Variable_Time, asms)
	defer delete(var_names)
	public_names := print_symbol_names(probe.items, .Public, asms)
	defer delete(public_names)
	fmt.printfln("constant-time symbols emitted and inspected: %d/%d", ct_found, ct_total)
	fmt.printfln("  %s", ct_names)
	fmt.printfln("_var control symbols emitted and inspected: %d/%d", var_found, var_total)
	fmt.printfln("  %s", var_names)
	fmt.printfln("public-data symbols emitted and inspected: %d/%d", public_found, public_total)
	fmt.printfln("  %s", public_names)
	report_allowlist(opt)
	allowlist_bad := report_allowlist_mismatches(findings[:], probe.items, opt)
	public_bad := report_public_list(probe.items, public_findings[:], asms)
	bad_findings := report_flagged(findings[:], probe.items)
	jump_total := 0
	div_total := 0
	index_total := 0
	for f in findings {
		switch f.kind {
		case .Jump:
			jump_total += 1
		case .Div:
			div_total += 1
		case .Indexed:
			index_total += 1
		}
	}
	fmt.printfln(
		"flagged instruction kinds: conditional_jumps=%d variable_latency_div=%d indexed_memory=%d",
		jump_total,
		div_total,
		index_total,
	)
	control_ok := reachable_branch_check(asms, probe.items)
	summary_bad := missing + bad_findings + allowlist_bad + public_bad
	if !control_ok {
		summary_bad += 1
	}
	if summary_bad == 0 {
		fmt.printfln(
			"asm result: clean (%d constant-time flagged instructions allowlisted, %d public-data flagged instructions in public list)",
			len(findings),
			len(public_findings),
		)
		return 0
	}
	fmt.printfln(
		"asm result: %d finding(s), %d missing symbol(s), %d allowlist mismatch(es), %d public-list error(s), self-check %s",
		bad_findings,
		missing,
		allowlist_bad + public_bad,
		public_bad,
		control_ok ? "pass" : "FAIL",
	)
	return 1
}
