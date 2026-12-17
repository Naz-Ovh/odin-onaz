// Allocating-free DNS resolver state machine. It does no I/O: callers send the
// packets from query_next_send, feed replies to query_on_reply, and call
// query_on_timeout when the returned deadline expires.
package dns

import "core:net"
import "core:time"

Request_Phase :: enum {
	Disabled,
	Need_Send,
	Awaiting,
	Done,
}

Request :: struct {
	qtype:        Record_Type,
	id:           u16,
	phase:        Request_Phase,
	transport:    Transport,
	server_index: int,
	attempt:      int,
	deadline:     time.Tick,
}

// Query is the resolver state machine. Its zero value is valid and idle.
// It borrows name and conf for its lifetime.
Query :: struct {
	conf:                 ^Config,
	name:                 string,
	family_mask:          Family_Mask,
	timeout:              time.Duration,
	attempts:             int,
	err:                  Error,
	status:               Status,
	terminal:             bool,
	candidate_index:      int,
	candidate_count:      int,
	candidate_buf:        [MAX_NAME_LEN]u8,
	candidate_len:        int,
	candidate_has_answer: bool,
	requests:             [2]Request,
	answers:              [MAX_ANSWER_RECORDS]Answer_Record,
	answer_count:         int,
	min_ttl:              u32,
	packet_buf:           [MAX_QUERY_PACKET]u8,
	saw_nxdomain:         bool,
	saw_nodata:           bool,
	saw_failure:          bool,
	saw_server_rcode:     bool,
	had_timeout:          bool,
	cand_nxdomain:        bool,
	cand_nodata:          bool,
	cand_failure:         bool,
}

query_fail :: proc(q: ^Query, err: Error, status: Status) {
	q.err = err
	q.status = status
	q.terminal = true
}

candidate_search_count :: proc(q: ^Query) -> int {
	if q.conf == nil || len(q.conf.search) == 0 {
		return 0
	}
	count := len(q.conf.search)
	if count > MAX_SEARCH_CANDIDATES - 1 {
		count = MAX_SEARCH_CANDIDATES - 1
	}
	return count
}

query_candidate_count :: proc(q: ^Query) -> int {
	if len(q.name) > 0 && q.name[len(q.name) - 1] == '.' {
		return 1
	}
	return candidate_search_count(q) + 1
}

count_dots :: proc(s: string) -> int {
	n := 0
	for i in 0 ..< len(s) {
		if s[i] == '.' {
			n += 1
		}
	}
	return n
}

trim_dots :: proc(s: string) -> string {
	out := s
	for len(out) > 0 && out[len(out) - 1] == '.' {
		out = out[:len(out) - 1]
	}
	for len(out) > 0 && out[0] == '.' {
		out = out[1:]
	}
	return out
}

build_candidate_name :: proc(q: ^Query, index: int) -> bool {
	base := q.name
	search_count := candidate_search_count(q)
	if len(base) > 0 && base[len(base) - 1] == '.' {
		if index != 0 {
			return false
		}
		if len(base) > len(q.candidate_buf) {
			return false
		}
		copy(q.candidate_buf[:len(base)], base)
		q.candidate_len = len(base)
		return true
	}
	if len(base) > len(q.candidate_buf) {
		return false
	}
	absolute_first := len(q.conf.search) == 0 || count_dots(base) >= q.conf.ndots
	use_suffix := false
	suffix := ""
	if absolute_first {
		if index > 0 && index <= search_count {
			suffix = trim_dots(q.conf.search[index - 1])
			use_suffix = len(suffix) > 0
		}
	} else {
		if index < search_count {
			suffix = trim_dots(q.conf.search[index])
			use_suffix = len(suffix) > 0
		}
	}
	need := len(base)
	if use_suffix {
		need += 1 + len(suffix)
	}
	if need > len(q.candidate_buf) {
		return false
	}
	copy(q.candidate_buf[:len(base)], base)
	off := len(base)
	if use_suffix {
		q.candidate_buf[off] = '.'
		off += 1
		copy(q.candidate_buf[off:off + len(suffix)], suffix)
		off += len(suffix)
	}
	q.candidate_len = off
	return true
}

reset_requests :: proc(q: ^Query) {
	id_a := random_transaction_id()
	id_aaaa := random_transaction_id()
	for id_aaaa == id_a {
		id_aaaa = random_transaction_id()
	}
	for i in 0 ..< 2 {
		q.requests[i] = {}
		family := Family(i == 0 ? .IP4 : .IP6)
		if family in q.family_mask {
			req := &q.requests[i]
			req.qtype = i == 0 ? .A : .AAAA
			req.id = i == 0 ? id_a : id_aaaa
			req.phase = .Need_Send
			req.transport = .UDP
			req.server_index = 0
			req.attempt = 0
		} else {
			q.requests[i].phase = .Disabled
		}
	}
	q.candidate_has_answer = false
	q.cand_nxdomain = false
	q.cand_nodata = false
	q.cand_failure = false
}

// query_begin initializes q for name, family_mask and conf and returns the
// initialized Query. The Query borrows name and conf; it does not allocate.
@(require_results)
query_begin :: proc(q: ^Query, name: string, family_mask: Family_Mask, conf: ^Config) -> Query {
	if q == nil {
		return Query{err = .Invalid_Config, status = .Failed, terminal = true}
	}
	q^ = {}
	q.name = name
	q.family_mask = family_mask
	q.conf = conf
	q.status = .Pending
	q.min_ttl = max(u32)
	if len(name) == 0 {
		query_fail(q, .Invalid_Name, .Failed)
		return q^
	}
	if family_mask == {} {
		query_fail(q, .Invalid_Config, .Failed)
		return q^
	}
	if conf == nil || len(conf.nameservers) == 0 {
		query_fail(q, .No_Nameservers, .Failed)
		return q^
	}
	q.timeout = conf.timeout > 0 ? conf.timeout : DEFAULT_TIMEOUT
	q.attempts = conf.attempts > 0 ? conf.attempts : DEFAULT_ATTEMPTS
	q.candidate_count = query_candidate_count(q)
	if q.candidate_count <= 0 {
		query_fail(q, .Invalid_Name, .Failed)
		return q^
	}
	if !build_candidate_name(q, 0) {
		query_fail(q, .Name_Too_Long, .Failed)
		return q^
	}
	reset_requests(q)
	return q^
}

// query_next_send returns the next packet the caller must send, or packet == nil
// when nothing is pending (waiting for replies, or terminal). For TCP, the
// caller frames packet with the RFC 1035 two-byte length prefix.
@(require_results)
query_next_send :: proc(
	q: ^Query,
) -> (server: net.Endpoint, packet: []u8, transport: Transport, deadline: time.Tick) {
	if q == nil || q.terminal || q.err != .None {
		return {}, nil, .UDP, {}
	}
	for i in 0 ..< 2 {
		req := &q.requests[i]
		if req.phase != .Need_Send {
			continue
		}
		if req.server_index < 0 || req.server_index >= len(q.conf.nameservers) {
			query_fail(q, .Invalid_Config, .Failed)
			return {}, nil, .UDP, {}
		}
		encoded, eerr := encode_query(
			q.packet_buf[:],
			req.id,
			string(q.candidate_buf[:q.candidate_len]),
			req.qtype,
		)
		if eerr != .None {
			query_fail(q, eerr, .Failed)
			return {}, nil, .UDP, {}
		}
		req.phase = .Awaiting
		req.deadline = time.tick_add(time.tick_now(), q.timeout)
		return q.conf.nameservers[req.server_index], encoded, req.transport, req.deadline
	}
	return {}, nil, .UDP, {}
}

enabled_requests_done :: proc(q: ^Query) -> bool {
	for i in 0 ..< 2 {
		if q.requests[i].phase == .Disabled {
			continue
		}
		if q.requests[i].phase != .Done {
			return false
		}
	}
	return true
}

advance_candidate :: proc(q: ^Query) {
	if q.cand_nxdomain {
		q.saw_nxdomain = true
	}
	if q.cand_nodata {
		q.saw_nodata = true
	}
	if q.cand_failure {
		q.saw_failure = true
	}
	q.candidate_index += 1
	if q.candidate_index >= q.candidate_count {
		if q.saw_nxdomain || q.saw_nodata {
			query_fail(q, .Host_Not_Found, .NotFound)
		} else if q.had_timeout && !q.saw_server_rcode {
			query_fail(q, .Timed_Out, .Failed)
		} else {
			query_fail(q, .Server_Failure, .Failed)
		}
		return
	}
	if !build_candidate_name(q, q.candidate_index) {
		query_fail(q, .Name_Too_Long, .Failed)
		return
	}
	reset_requests(q)
}

settle_candidate_if_done :: proc(q: ^Query) {
	if !enabled_requests_done(q) {
		return
	}
	if q.candidate_has_answer {
		q.status = .Answered
		q.terminal = true
		return
	}
	advance_candidate(q)
}

advance_request_failure :: proc(q: ^Query, req: ^Request) {
	if req.server_index + 1 < len(q.conf.nameservers) {
		req.server_index += 1
		req.phase = .Need_Send
		req.transport = .UDP
	} else if req.attempt + 1 < q.attempts {
		req.attempt += 1
		req.server_index = 0
		req.phase = .Need_Send
		req.transport = .UDP
	} else {
		req.phase = .Done
		q.cand_failure = true
	}
}

find_awaiting_request :: proc(q: ^Query, id: u16) -> ^Request {
	for i in 0 ..< 2 {
		req := &q.requests[i]
		if req.phase == .Awaiting && req.id == id {
			return req
		}
	}
	return nil
}

// extract_family_answers follows CNAMEs from qname and collects matching
// A/AAAA records into out.
extract_family_answers :: proc(
	msg: ^Parsed_Message,
	qname: string,
	qtype: Record_Type,
	out: []Answer_Record,
) -> int {
	current := qname
	seen: [MAX_CNAME_CHAIN]string
	seen_count := 0
	written := 0
	for depth := 0; depth < MAX_CNAME_CHAIN; depth += 1 {
		found := false
		for i in 0 ..< msg.answer_count {
			rec := msg.answers[i]
			if rec.rtype != qtype || rec.class != CLASS_IN || rec.address == nil {
				continue
			}
			if !names_equal(message_record_name(msg, i), current) {
				continue
			}
			found = true
			if written < len(out) {
				out[written] = Answer_Record{address = rec.address, ttl = rec.ttl}
				written += 1
			}
		}
		if found {
			break
		}
		target := ""
		for i in 0 ..< msg.answer_count {
			rec := msg.answers[i]
			if rec.rtype != .CNAME {
				continue
			}
			if names_equal(message_record_name(msg, i), current) {
				target = message_record_target(msg, i)
				break
			}
		}
		if len(target) == 0 {
			break
		}
		loop := false
		for i in 0 ..< seen_count {
			if names_equal(seen[i], target) {
				loop = true
				break
			}
		}
		if loop || seen_count >= len(seen) {
			break
		}
		seen[seen_count] = target
		seen_count += 1
		current = target
	}
	return written
}

add_query_answers :: proc(q: ^Query, found: []Answer_Record, count: int) -> int {
	added := 0
	for i in 0 ..< count {
		rec := found[i]
		duplicate := false
		for j in 0 ..< q.answer_count {
			if q.answers[j].address == rec.address {
				duplicate = true
				break
			}
		}
		if duplicate {
			continue
		}
		if q.answer_count >= len(q.answers) {
			break
		}
		q.answers[q.answer_count] = rec
		q.answer_count += 1
		if rec.ttl < q.min_ttl {
			q.min_ttl = rec.ttl
		}
		added += 1
	}
	return added
}

handle_no_error :: proc(q: ^Query, req: ^Request, msg: ^Parsed_Message) {
	found: [MAX_ANSWER_RECORDS]Answer_Record
	count := extract_family_answers(msg, string(q.candidate_buf[:q.candidate_len]), req.qtype, found[:])
	added := 0
	if count > 0 {
		added = add_query_answers(q, found[:], count)
	}
	req.phase = .Done
	if added > 0 {
		q.candidate_has_answer = true
	} else {
		q.cand_nodata = true
	}
}

// query_on_reply feeds one received DNS response. Mismatched or malformed
// packets are ignored and leave the query Pending.
query_on_reply :: proc(q: ^Query, bytes: []u8) -> (Status, Answer) {
	if q == nil {
		return .Failed, {}
	}
	if q.terminal || q.err != .None {
		return q.status, query_answer(q)
	}
	h, herr := parse_header(bytes)
	if herr != .None || !h.is_response {
		return q.status, query_answer(q)
	}
	req := find_awaiting_request(q, h.id)
	if req == nil {
		return q.status, query_answer(q)
	}
	qname := string(q.candidate_buf[:q.candidate_len])
	if !response_matches_raw(bytes, h, req.id, qname, req.qtype) {
		return q.status, query_answer(q)
	}
	if h.truncated {
		if req.transport == .UDP {
			req.transport = .TCP
			req.phase = .Need_Send
			return q.status, query_answer(q)
		}
		q.cand_failure = true
		advance_request_failure(q, req)
		settle_candidate_if_done(q)
		return q.status, query_answer(q)
	}
	msg: Parsed_Message
	if perr := parse_message(bytes, &msg); perr != .None {
		q.cand_failure = true
		advance_request_failure(q, req)
		settle_candidate_if_done(q)
		return q.status, query_answer(q)
	}
	switch msg.header.rcode {
	case .No_Error:
		handle_no_error(q, req, &msg)
		settle_candidate_if_done(q)
	case .Name_Error:
		if q.candidate_has_answer {
			req.phase = .Done
			q.cand_nodata = true
			settle_candidate_if_done(q)
		} else {
			q.cand_nxdomain = true
			for i in 0 ..< 2 {
				if q.requests[i].phase != .Disabled {
					q.requests[i].phase = .Done
				}
			}
			settle_candidate_if_done(q)
		}
	case .Form_Error, .Server_Failure, .Not_Implemented, .Refused, .YX_Domain,
		.YX_RRSet, .NX_RRSet, .Not_Auth, .Not_Zone:
		q.saw_server_rcode = true
		q.cand_failure = true
		advance_request_failure(q, req)
		settle_candidate_if_done(q)
	}
	return q.status, query_answer(q)
}

// query_on_timeout expires all currently awaiting sends (the caller invokes it
// at the deadline returned by query_next_send) and advances retries/servers.
query_on_timeout :: proc(q: ^Query) -> Status {
	if q == nil {
		return .Failed
	}
	if q.terminal || q.err != .None {
		return q.status
	}
	any := false
	for i in 0 ..< 2 {
		req := &q.requests[i]
		if req.phase != .Awaiting {
			continue
		}
		any = true
		q.had_timeout = true
		q.cand_failure = true
		advance_request_failure(q, req)
	}
	if any {
		settle_candidate_if_done(q)
	}
	return q.status
}

// query_status returns the current Status.
@(require_results)
query_status :: proc(q: ^Query) -> Status {
	if q == nil {
		return .Failed
	}
	return q.status
}

// query_error returns the terminal Error, or None while pending.
@(require_results)
query_error :: proc(q: ^Query) -> Error {
	if q == nil {
		return .Invalid_Config
	}
	return q.err
}

// query_answer returns the borrowed current Answer.
@(require_results)
query_answer :: proc(q: ^Query) -> Answer {
	if q == nil || q.answer_count == 0 {
		return {}
	}
	ttl := q.min_ttl
	return Answer{records = q.answers[:q.answer_count], min_ttl = ttl}
}
