package ono

import "core:sync"
import "core:time"

// ws_topic_is_releasable tells whether one topic may be swept. The caller holds topics_mu.
@(private)
ws_topic_is_releasable :: proc(info: ^Ws_Topic_Info, now: time.Tick) -> bool {
	if info == nil || info.holders != 0 {
		return false
	}
	sync.mutex_lock(&info.mutex)
	defer sync.mutex_unlock(&info.mutex)
	return info.members == 0 && sync.atomic_load_explicit(&info.flights, .Acquire) == 0 &&
		ws_topic_expired_locked(info, now)
}

// ws_topics_sweep frees expired empty topics of every app state of one loop.
@(private)
ws_topics_sweep :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	now := time.tick_now()
	for state in l.apps {
		ws_topics_sweep_state(state, now)
	}
}

// ws_topics_sweep_state frees the expired empty topics of one tree registry.
@(private)
ws_topics_sweep_state :: proc(state: ^Ws_App, now: time.Tick) {
	if state == nil {
		return
	}
	tree := ws_topic_tree_of(state)
	if state != tree {
		return
	}
	removed := make([dynamic]^Ws_Topic_Info, 0, 0, tree.allocator)
	sync.mutex_lock(&tree.topics_mu)
	for _, info in tree.topics {
		if ws_topic_is_releasable(info, now) {
			if _, aerr := append(&removed, info); aerr != nil {
				continue
			}
		}
	}
	for info in removed {
		delete_key(&tree.topics, info.name)
		if info.pattern != nil && info.pattern.alive > 0 {
			info.pattern.alive -= 1
		}
		if info.seq > tree.topic_seq_floor {
			tree.topic_seq_floor = info.seq
		}
	}
	sync.mutex_unlock(&tree.topics_mu)
	for info in removed {
		ws_topic_info_free(info)
	}
	delete(removed)
}

// ws_topic_dead_free_all frees every unlinked member record waiting at the turn end. Loop thread only.
@(private)
ws_topic_dead_free_all :: proc(l: ^Ws_Loop) {
	if l == nil {
		return
	}
	for l.topic_dead_head != nil {
		member := l.topic_dead_head
		l.topic_dead_head = member.next
		member.next = nil
		free(member, l.allocator)
	}
}
