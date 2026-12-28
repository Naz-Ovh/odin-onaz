package ono

import "core:strings"
import "core:sync"

// ws_topic_register registers one topic pattern on the app that owns it and returns a startup problem or empty.
// Fails: the problem text for a wrong pattern or rule, a duplicate pattern, or registration after start.
// Memory: pattern and rule are copied; they may live on the caller's stack.
// Thread: call before start. Use: problem := ono.ws_topic_register(&app, "prices/*", rule)
ws_topic_register :: proc(app: ^App($S), pattern: string, rule: Ws_Topic_Rule) -> string {
	root := app_root(app)
	if root == nil {
		return "the app is nil"
	}
	if !app_writable(root, "realtime topic", pattern) {
		return "registration is closed"
	}
	if problem := ws_topic_pattern_problem(pattern, rule); len(problem) > 0 {
		return problem
	}
	state := ws_app_ensure(root)
	if state == nil {
		return "out of memory"
	}
	resolved := rule
	if resolved.history_bytes == 0 {
		resolved.history_bytes = WS_TOPIC_DEFAULT_HISTORY_BYTES
	}
	if resolved.max_topics == 0 {
		resolved.max_topics = WS_TOPIC_DEFAULT_MAX_TOPICS
	}
	if resolved.presence_ms == 0 {
		resolved.presence_ms = WS_TOPIC_DEFAULT_PRESENCE_MS
	}
	if resolved.max_me_bytes == 0 {
		resolved.max_me_bytes = WS_TOPIC_DEFAULT_MAX_ME_BYTES
	}
	if resolved.presence_max == 0 {
		resolved.presence_max = WS_TOPIC_DEFAULT_PRESENCE_MAX
	}
	text, cerr := strings.clone(pattern, state.allocator)
	if cerr != nil {
		return "out of memory"
	}
	pat, perr := new(Ws_Topic_Pattern, state.allocator)
	if perr != nil || pat == nil {
		delete(text, state.allocator)
		return "out of memory"
	}
	wildcard := strings.has_suffix(pattern, "/*")
	prefix := text
	if wildcard {
		prefix = text[:len(text) - 2]
	}
	pat^ = Ws_Topic_Pattern{text = text, prefix = prefix, wildcard = wildcard, rule = resolved}
	sync.mutex_lock(&state.topics_mu)
	for known in state.topic_patterns {
		if known.text == text {
			sync.mutex_unlock(&state.topics_mu)
			delete(text, state.allocator)
			free(pat, state.allocator)
			return "a topic pattern is registered twice"
		}
	}
	if _, aerr := append(&state.topic_patterns, pat); aerr != nil {
		sync.mutex_unlock(&state.topics_mu)
		delete(text, state.allocator)
		free(pat, state.allocator)
		return "out of memory"
	}
	sync.atomic_add_explicit(&state.topic_patterns_n, 1, .Relaxed)
	sync.mutex_unlock(&state.topics_mu)
	return ""
}

// ws_topics_merge_patterns fixes the tree pattern list of the tree root at compile and rejects a pattern registered in two apps.
@(private)
ws_topics_merge_patterns :: proc(root: ^App($S), tree: ^Ws_App) -> bool {
	if tree == nil {
		return false
	}
	clear(&tree.topic_patterns_all)
	for st in tree.all {
		if st != nil {
			st.topic_tree = tree
		}
	}
	for st in tree.all {
		if st == nil {
			continue
		}
		for pat in st.topic_patterns {
			for known in tree.topic_patterns_all {
				if known.text == pat.text {
					app_note(root, "realtime topic", pat.text, "a topic pattern is registered twice")
					return false
				}
			}
			if _, aerr := append(&tree.topic_patterns_all, pat); aerr != nil {
				app_note(root, "realtime topic", pat.text, "out of memory")
				return false
			}
		}
	}
	sync.atomic_store_explicit(&tree.topic_patterns_n, u32(len(tree.topic_patterns_all)), .Relaxed)
	return true
}

// ws_topic_pattern_in finds the pattern of topic in one list: an exact name first, then the longest wildcard prefix.
@(private)
ws_topic_pattern_in :: proc(list: [dynamic]^Ws_Topic_Pattern, topic: string) -> ^Ws_Topic_Pattern {
	for pat in list {
		if !pat.wildcard && pat.text == topic {
			return pat
		}
	}
	best: ^Ws_Topic_Pattern
	for pat in list {
		if !pat.wildcard {
			continue
		}
		p := pat.prefix
		if len(topic) > len(p) + 1 && strings.has_prefix(topic, p) && topic[len(p)] == '/' {
			if best == nil || len(p) > len(best.prefix) {
				best = pat
			}
		}
	}
	return best
}

// ws_topic_pattern_find returns the tree pattern of topic. Patterns never change after the start, so this reads without a lock.
@(private)
ws_topic_pattern_find :: proc(tree: ^Ws_App, topic: string) -> ^Ws_Topic_Pattern {
	if tree == nil || len(topic) == 0 || len(topic) > WS_TOPIC_MAX_NAME_BYTES {
		return nil
	}
	if len(tree.topic_patterns_all) > 0 {
		return ws_topic_pattern_in(tree.topic_patterns_all, topic)
	}
	for st in tree.all {
		if st != nil && len(st.topic_patterns) > 0 {
			if pat := ws_topic_pattern_in(st.topic_patterns, topic); pat != nil && !pat.wildcard {
				return pat
			}
		}
	}
	best: ^Ws_Topic_Pattern
	for st in tree.all {
		if st == nil {
			continue
		}
		if pat := ws_topic_pattern_in(st.topic_patterns, topic); pat != nil {
			if best == nil || len(pat.prefix) > len(best.prefix) {
				best = pat
			}
		}
	}
	if best == nil {
		return ws_topic_pattern_in(tree.topic_patterns, topic)
	}
	return best
}
