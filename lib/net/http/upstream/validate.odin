package upstream

// validate_targets parses and resolves each target once, without keeping any connection or
// memory. It reports the first problem, so a server can refuse bad targets at startup.
@(require_results)
validate_targets :: proc(targets: []string, allocator := context.allocator) -> Error {
	if len(targets) == 0 || len(targets) > int(max(u16)) {
		return .Invalid
	}
	for text in targets {
		t, err := parse_target(text, allocator)
		if err != .None {
			return err
		}
		target_free(&t, allocator)
	}
	return .None
}
