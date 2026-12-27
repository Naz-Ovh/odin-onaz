/* h2o (libh2o-evloop, HTTP/1 only) server of the cross-framework benchmark:
 * the same routes and bodies as the ono, Bun and Go servers in ../ . JSON by
 * hand with the same strictness as the Go server; WebSocket is not supported
 * (h2o's ws is a separate protocol handler) and /ws answers 404. One evloop
 * thread per --loops value on a SO_REUSEPORT listener. */
#define _GNU_SOURCE
#include "h2o.h"
#include "h2o/http1.h"
#include "h2o/socket/evloop.h"

#include <arpa/inet.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static const char ROOT_BODY[] = "Hello, World!";
static const char TEXT_CT[] = "text/plain; charset=utf-8";
static const char JSON_CT[] = "application/json";
static const char FILE_CT[] = "application/octet-stream";
static char file_body[64 * 1024];
static int listen_port;
static h2o_globalconf_t globalconf;
static h2o_hostconf_t *hostconf_g;

/* ---- hand JSON: strict like Go's encoding/json into (string, int) ---- */

typedef struct {
	const char *s;
	size_t len;
	size_t pos;
} JParser;

static void j_skip_ws(JParser *p)
{
	while (p->pos < p->len && (p->s[p->pos] == ' ' || p->s[p->pos] == '\t' || p->s[p->pos] == '\n' || p->s[p->pos] == '\r'))
		p->pos++;
}

static int j_hex4(JParser *p, uint32_t *cp)
{
	if (p->len - p->pos < 4)
		return 0;
	*cp = 0;
	for (int i = 0; i < 4; i++) {
		char c = p->s[p->pos++];
		*cp <<= 4;
		if (c >= '0' && c <= '9')
			*cp |= (uint32_t)(c - '0');
		else if (c >= 'a' && c <= 'f')
			*cp |= (uint32_t)(c - 'a' + 10);
		else if (c >= 'A' && c <= 'F')
			*cp |= (uint32_t)(c - 'A' + 10);
		else
			return 0;
	}
	return 1;
}

static void j_emit(char *out, size_t cap, size_t *total, char c)
{
	if (out != NULL && *total < cap)
		out[*total] = c;
	(*total)++;
}

static void j_emit_cp(char *out, size_t cap, size_t *total, uint32_t cp)
{
	if (cp < 0x80) {
		j_emit(out, cap, total, (char)cp);
	} else if (cp < 0x800) {
		j_emit(out, cap, total, (char)(0xc0 | (cp >> 6)));
		j_emit(out, cap, total, (char)(0x80 | (cp & 0x3f)));
	} else if (cp < 0x10000) {
		j_emit(out, cap, total, (char)(0xe0 | (cp >> 12)));
		j_emit(out, cap, total, (char)(0x80 | ((cp >> 6) & 0x3f)));
		j_emit(out, cap, total, (char)(0x80 | (cp & 0x3f)));
	} else {
		j_emit(out, cap, total, (char)(0xf0 | (cp >> 18)));
		j_emit(out, cap, total, (char)(0x80 | ((cp >> 12) & 0x3f)));
		j_emit(out, cap, total, (char)(0x80 | ((cp >> 6) & 0x3f)));
		j_emit(out, cap, total, (char)(0x80 | (cp & 0x3f)));
	}
}

/* Decodes one JSON string (already at the opening quote). Stores at most cap
 * bytes in out but always counts the full decoded length in *out_len. */
static int j_parse_string(JParser *p, char *out, size_t cap, size_t *out_len)
{
	if (p->pos >= p->len || p->s[p->pos] != '"')
		return 0;
	p->pos++;
	size_t total = 0;
	while (p->pos < p->len) {
		unsigned char c = (unsigned char)p->s[p->pos++];
		if (c == '"') {
			*out_len = total;
			return 1;
		}
		if (c < 0x20)
			return 0;
		if (c == '\\') {
			if (p->pos >= p->len)
				return 0;
			char e = p->s[p->pos++];
			switch (e) {
			case '"': j_emit(out, cap, &total, '"'); break;
			case '\\': j_emit(out, cap, &total, '\\'); break;
			case '/': j_emit(out, cap, &total, '/'); break;
			case 'b': j_emit(out, cap, &total, '\b'); break;
			case 'f': j_emit(out, cap, &total, '\f'); break;
			case 'n': j_emit(out, cap, &total, '\n'); break;
			case 'r': j_emit(out, cap, &total, '\r'); break;
			case 't': j_emit(out, cap, &total, '\t'); break;
			case 'u': {
				uint32_t cp = 0;
				if (!j_hex4(p, &cp))
					return 0;
				if (cp >= 0xd800 && cp <= 0xdbff) {
					if (p->len - p->pos < 2 || p->s[p->pos] != '\\' || p->s[p->pos + 1] != 'u')
						return 0;
					p->pos += 2;
					uint32_t lo = 0;
					if (!j_hex4(p, &lo) || lo < 0xdc00 || lo > 0xdfff)
						return 0;
					cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
				} else if (cp >= 0xdc00 && cp <= 0xdfff) {
					return 0;
				}
				j_emit_cp(out, cap, &total, cp);
				break;
			}
			default:
				return 0;
			}
		} else if (c < 0x80) {
			j_emit(out, cap, &total, (char)c);
		} else {
			/* Validate one multi-byte UTF-8 sequence, copying it verbatim. */
			int extra = 0;
			uint32_t cp = 0;
			uint32_t minv = 0;
			if ((c & 0xe0) == 0xc0) {
				extra = 1; cp = c & 0x1f; minv = 0x80;
			} else if ((c & 0xf0) == 0xe0) {
				extra = 2; cp = c & 0x0f; minv = 0x800;
			} else if ((c & 0xf8) == 0xf0) {
				extra = 3; cp = c & 0x07; minv = 0x10000;
			} else {
				return 0;
			}
			j_emit(out, cap, &total, (char)c);
			for (int i = 0; i < extra; i++) {
				if (p->pos >= p->len)
					return 0;
				unsigned char cc = (unsigned char)p->s[p->pos++];
				if ((cc & 0xc0) != 0x80)
					return 0;
				cp = (cp << 6) | (cc & 0x3f);
				j_emit(out, cap, &total, (char)cc);
			}
			if (cp < minv || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff))
				return 0;
		}
	}
	return 0;
}

/* Parses an integer token. Fraction/exponent forms are rejected, like Go
 * unmarshaling a non-integer number into an int field. */
static int j_parse_int(JParser *p, long long *out)
{
	j_skip_ws(p);
	int neg = 0;
	if (p->pos < p->len && p->s[p->pos] == '-') {
		neg = 1;
		p->pos++;
	}
	if (p->pos >= p->len || p->s[p->pos] < '0' || p->s[p->pos] > '9')
		return 0;
	uint64_t mag = 0;
	int huge = 0;
	if (p->s[p->pos] == '0') {
		p->pos++;
		if (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9')
			return 0;
	} else {
		while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9') {
			uint64_t d = (uint64_t)(p->s[p->pos++] - '0');
			if (mag > (UINT64_MAX - d) / 10)
				huge = 1;
			else
				mag = mag * 10 + d;
		}
	}
	if (p->pos < p->len && (p->s[p->pos] == '.' || p->s[p->pos] == 'e' || p->s[p->pos] == 'E'))
		return 0;
	if (huge || mag > 1000000000ULL) {
		*out = neg ? -1000000001LL : 1000000001LL;
		return 1;
	}
	*out = neg ? -(long long)mag : (long long)mag;
	return 1;
}

/* Validates (and skips) any JSON value, for unknown object fields. */
static int j_skip_value(JParser *p, int depth)
{
	if (depth > 100)
		return 0;
	j_skip_ws(p);
	if (p->pos >= p->len)
		return 0;
	char c = p->s[p->pos];
	if (c == '"') {
		size_t n = 0;
		return j_parse_string(p, NULL, 0, &n);
	}
	if (c == '{') {
		p->pos++;
		j_skip_ws(p);
		if (p->pos < p->len && p->s[p->pos] == '}') {
			p->pos++;
			return 1;
		}
		for (;;) {
			j_skip_ws(p);
			size_t n = 0;
			if (!j_parse_string(p, NULL, 0, &n))
				return 0;
			j_skip_ws(p);
			if (p->pos >= p->len || p->s[p->pos] != ':')
				return 0;
			p->pos++;
			if (!j_skip_value(p, depth + 1))
				return 0;
			j_skip_ws(p);
			if (p->pos < p->len && p->s[p->pos] == ',') {
				p->pos++;
				continue;
			}
			if (p->pos < p->len && p->s[p->pos] == '}') {
				p->pos++;
				return 1;
			}
			return 0;
		}
	}
	if (c == '[') {
		p->pos++;
		j_skip_ws(p);
		if (p->pos < p->len && p->s[p->pos] == ']') {
			p->pos++;
			return 1;
		}
		for (;;) {
			if (!j_skip_value(p, depth + 1))
				return 0;
			j_skip_ws(p);
			if (p->pos < p->len && p->s[p->pos] == ',') {
				p->pos++;
				continue;
			}
			if (p->pos < p->len && p->s[p->pos] == ']') {
				p->pos++;
				return 1;
			}
			return 0;
		}
	}
	if (c == 't') {
		if (p->len - p->pos < 4 || memcmp(p->s + p->pos, "true", 4) != 0)
			return 0;
		p->pos += 4;
		return 1;
	}
	if (c == 'f') {
		if (p->len - p->pos < 5 || memcmp(p->s + p->pos, "false", 5) != 0)
			return 0;
		p->pos += 5;
		return 1;
	}
	if (c == 'n') {
		if (p->len - p->pos < 4 || memcmp(p->s + p->pos, "null", 4) != 0)
			return 0;
		p->pos += 4;
		return 1;
	}
	/* Number grammar: -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)? */
	if (c == '-')
		p->pos++;
	if (p->pos >= p->len || p->s[p->pos] < '0' || p->s[p->pos] > '9')
		return 0;
	if (p->s[p->pos] == '0') {
		p->pos++;
	} else {
		while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9')
			p->pos++;
	}
	if (p->pos < p->len && p->s[p->pos] == '.') {
		p->pos++;
		if (p->pos >= p->len || p->s[p->pos] < '0' || p->s[p->pos] > '9')
			return 0;
		while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9')
			p->pos++;
	}
	if (p->pos < p->len && (p->s[p->pos] == 'e' || p->s[p->pos] == 'E')) {
		p->pos++;
		if (p->pos < p->len && (p->s[p->pos] == '+' || p->s[p->pos] == '-'))
			p->pos++;
		if (p->pos >= p->len || p->s[p->pos] < '0' || p->s[p->pos] > '9')
			return 0;
		while (p->pos < p->len && p->s[p->pos] >= '0' && p->s[p->pos] <= '9')
			p->pos++;
	}
	return 1;
}

/* Validates {"name":string,"age":int} like the Go server. On success name
 * holds the decoded bytes (at most cap stored) and *name_len its full length. */
static int j_parse_body(const char *body, size_t len, char *name, size_t cap, size_t *name_len, long long *age)
{
	JParser p;
	p.s = body;
	p.len = len;
	p.pos = 0;
	j_skip_ws(&p);
	if (p.pos >= p.len || p.s[p.pos] != '{')
		return 0;
	p.pos++;
	int has_name = 0;
	int has_age = 0;
	long long age_value = 0;
	size_t decoded_len = 0;
	j_skip_ws(&p);
	if (p.pos < p.len && p.s[p.pos] == '}') {
		p.pos++;
	} else {
		for (;;) {
			j_skip_ws(&p);
			char key[64];
			size_t klen = 0;
			if (!j_parse_string(&p, key, sizeof key, &klen))
				return 0;
			j_skip_ws(&p);
			if (p.pos >= p.len || p.s[p.pos] != ':')
				return 0;
			p.pos++;
			int is_name = klen == 4 && memcmp(key, "name", 4) == 0;
			int is_age = klen == 3 && memcmp(key, "age", 3) == 0;
			if (is_name) {
				j_skip_ws(&p);
				if (!j_parse_string(&p, name, cap, &decoded_len))
					return 0;
				has_name = 1;
			} else if (is_age) {
				if (!j_parse_int(&p, &age_value))
					return 0;
				has_age = 1;
			} else if (!j_skip_value(&p, 0)) {
				return 0;
			}
			j_skip_ws(&p);
			if (p.pos < p.len && p.s[p.pos] == ',') {
				p.pos++;
				continue;
			}
			if (p.pos < p.len && p.s[p.pos] == '}') {
				p.pos++;
				break;
			}
			return 0;
		}
	}
	j_skip_ws(&p);
	if (p.pos != p.len || !has_name || !has_age)
		return 0;
	if (decoded_len < 1 || decoded_len > 64 || age_value < 0 || age_value > 120)
		return 0;
	*name_len = decoded_len;
	*age = age_value;
	return 1;
}

/* Writes in as a quoted JSON string into out (cap must hold len*6+2). */
static size_t j_escape(char *out, const char *in, size_t len)
{
	static const char hexd[] = "0123456789abcdef";
	size_t n = 0;
	out[n++] = '"';
	for (size_t i = 0; i < len; i++) {
		unsigned char c = (unsigned char)in[i];
		switch (c) {
		case '"': out[n++] = '\\'; out[n++] = '"'; break;
		case '\\': out[n++] = '\\'; out[n++] = '\\'; break;
		case '\b': out[n++] = '\\'; out[n++] = 'b'; break;
		case '\f': out[n++] = '\\'; out[n++] = 'f'; break;
		case '\n': out[n++] = '\\'; out[n++] = 'n'; break;
		case '\r': out[n++] = '\\'; out[n++] = 'r'; break;
		case '\t': out[n++] = '\\'; out[n++] = 't'; break;
		default:
			if (c < 0x20) {
				out[n++] = '\\'; out[n++] = 'u'; out[n++] = '0'; out[n++] = '0';
				out[n++] = hexd[c >> 4];
				out[n++] = hexd[c & 0xf];
			} else {
				out[n++] = (char)c;
			}
			break;
		}
	}
	out[n++] = '"';
	return n;
}

/* ---- request id (splitmix64 on a thread-local state) ---- */

static uint64_t next_random(void)
{
	static __thread uint64_t state;
	if (state == 0) {
		struct timespec ts;
		clock_gettime(CLOCK_MONOTONIC, &ts);
		state = (uint64_t)ts.tv_nsec ^ ((uint64_t)ts.tv_sec << 32) ^ (uint64_t)(uintptr_t)&state;
		if (state == 0)
			state = 0x9e3779b97f4a7c15ULL;
	}
	state += 0x9e3779b97f4a7c15ULL;
	uint64_t z = state;
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
	z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
	return z ^ (z >> 31);
}

static void format_request_id(char out[33])
{
	static const char hexd[] = "0123456789abcdef";
	for (int half = 0; half < 2; half++) {
		uint64_t v = next_random();
		for (int i = 0; i < 16; i++)
			out[half * 16 + i] = hexd[(v >> (60 - 4 * i)) & 0xf];
	}
	out[32] = '\0';
}

/* ---- response helpers ---- */

static void gen_proceed(h2o_generator_t *self, h2o_req_t *req)
{
	(void)self;
	(void)req;
}

static void gen_stop(h2o_generator_t *self, h2o_req_t *req)
{
	(void)self;
	(void)req;
}

/* Sends one fixed answer. With mw set, adds the /mw middleware headers. */
static void reply(h2o_req_t *req, int status, const char *reason, const char *ct,
		  const char *body, size_t len, int mw, const struct timespec *start)
{
	req->res.status = status;
	req->res.reason = reason;
	h2o_add_header(&req->pool, &req->res.headers, H2O_TOKEN_CONTENT_TYPE, NULL, ct, strlen(ct));
	if (mw) {
		/* h2o keeps the pointers of header values, so they live in the request pool. */
		char *id = h2o_mem_alloc_pool(&req->pool, char, 33);
		format_request_id(id);
		h2o_add_header_by_str(&req->pool, &req->res.headers, H2O_STRLIT("x-request-id"), 1,
				      "X-Request-Id", id, 32);
		h2o_add_header_by_str(&req->pool, &req->res.headers, H2O_STRLIT("access-control-allow-origin"), 1,
				      "Access-Control-Allow-Origin", H2O_STRLIT("*"));
		struct timespec now;
		clock_gettime(CLOCK_MONOTONIC, &now);
		long long us = (long long)(now.tv_sec - start->tv_sec) * 1000000LL +
			       (now.tv_nsec - start->tv_nsec) / 1000;
		if (us < 0)
			us = 0;
		char *us_buf = h2o_mem_alloc_pool(&req->pool, char, 24);
		snprintf(us_buf, 24, "%lld", us);
		h2o_add_header_by_str(&req->pool, &req->res.headers, H2O_STRLIT("x-response-time-us"), 1,
				      "X-Response-Time-Us", us_buf, strlen(us_buf));
		char *ms_buf = h2o_mem_alloc_pool(&req->pool, char, 40);
		snprintf(ms_buf, 40, "total;dur=%.3f", (double)us / 1000.0);
		h2o_add_header_by_str(&req->pool, &req->res.headers, H2O_STRLIT("server-timing"), 1,
				      "Server-Timing", ms_buf, strlen(ms_buf));
	}
	req->res.content_length = len;
	h2o_generator_t *gen = h2o_mem_alloc_pool(&req->pool, h2o_generator_t, 1);
	gen->proceed = gen_proceed;
	gen->stop = gen_stop;
	h2o_start_response(req, gen);
	h2o_iovec_t buf;
	buf.base = (char *)body;
	buf.len = len;
	h2o_send(req, &buf, 1, H2O_SEND_STATE_FINAL);
}

/* Path equality against a string literal. */
static int path_is(const char *path, size_t len, const char *lit)
{
	size_t n = strlen(lit);
	return len == n && memcmp(path, lit, n) == 0;
}

typedef struct {
	h2o_handler_t super;
} BenchHandler;

/* Routes by method and normalized path; unknown routes delegate to h2o. */
static int on_req(h2o_handler_t *self, h2o_req_t *req)
{
	(void)self;
	struct timespec start;
	clock_gettime(CLOCK_MONOTONIC, &start);
	const char *method = req->method.base;
	size_t mlen = req->method.len;
	const char *path = req->path_normalized.base;
	size_t plen = req->path_normalized.len;
	int is_get = mlen == 3 && memcmp(method, "GET", 3) == 0;
	if (is_get && (path_is(path, plen, "/") || path_is(path, plen, "/static"))) {
		reply(req, 200, "OK", TEXT_CT, ROOT_BODY, sizeof ROOT_BODY - 1, 0, NULL);
		return 0;
	}
	if (is_get && path_is(path, plen, "/mw")) {
		reply(req, 200, "OK", TEXT_CT, ROOT_BODY, sizeof ROOT_BODY - 1, 1, &start);
		return 0;
	}
	if (is_get && plen > 6 && memcmp(path, "/user/", 6) == 0) {
		const char *id = path + 6;
		size_t idlen = plen - 6;
		if (memchr(id, '/', idlen) != NULL)
			return -1;
		size_t cap = idlen * 6 + 32;
		char *body = h2o_mem_alloc_pool(&req->pool, char, cap);
		size_t n = 0;
		memcpy(body + n, "{\"id\":", 6);
		n += 6;
		n += j_escape(body + n, id, idlen);
		memcpy(body + n, ",\"name\":\"user\"}", 15);
		n += 15;
		reply(req, 200, "OK", JSON_CT, body, n, 0, NULL);
		return 0;
	}
	if (mlen == 4 && memcmp(method, "POST", 4) == 0 && path_is(path, plen, "/json")) {
		const char *body = req->entity.base != NULL ? req->entity.base : "";
		char name[65];
		size_t name_len = 0;
		long long age = 0;
		if (!j_parse_body(body, req->entity.len, name, sizeof name, &name_len, &age)) {
			reply(req, 400, "Bad Request", TEXT_CT, "invalid json", 12, 0, NULL);
			return 0;
		}
		size_t cap = name_len * 6 + 32;
		char *out = h2o_mem_alloc_pool(&req->pool, char, cap);
		size_t n = 0;
		memcpy(out + n, "{\"name\":", 8);
		n += 8;
		n += j_escape(out + n, name, name_len);
		n += (size_t)snprintf(out + n, cap - n, ",\"age\":%lld}", age);
		reply(req, 200, "OK", JSON_CT, out, n, 0, NULL);
		return 0;
	}
	if (is_get && path_is(path, plen, "/file")) {
		reply(req, 200, "OK", FILE_CT, file_body, sizeof file_body, 0, NULL);
		return 0;
	}
	if (path_is(path, plen, "/ws")) {
		reply(req, 404, "Not Found", TEXT_CT, "not supported", 13, 0, NULL);
		return 0;
	}
	return -1;
}

/* ---- one evloop thread ---- */

typedef struct {
	h2o_evloop_t *loop;
	h2o_context_t ctx;
	h2o_accept_ctx_t accept_ctx;
	int failed;
} Worker;

static void on_accept(h2o_socket_t *listener, const char *err)
{
	(void)err;
	Worker *w = listener->data;
	for (;;) {
		h2o_socket_t *sock = h2o_evloop_socket_accept(listener);
		if (sock == NULL)
			return;
		struct timeval connected_at = h2o_gettimeofday(w->loop);
		h2o_http1_accept(&w->accept_ctx, sock, connected_at);
	}
}

static void *worker_main(void *arg)
{
	Worker *w = arg;
	w->loop = h2o_evloop_create();
	if (w->loop == NULL) {
		w->failed = 1;
		return NULL;
	}
	h2o_context_init(&w->ctx, w->loop, &globalconf);
	h2o_context_init_pathconf_context(&w->ctx, &hostconf_g->fallback_path);
	for (size_t i = 0; i < hostconf_g->paths.size; i++)
		h2o_context_init_pathconf_context(&w->ctx, hostconf_g->paths.entries[i]);
	memset(&w->accept_ctx, 0, sizeof w->accept_ctx);
	w->accept_ctx.ctx = &w->ctx;
	w->accept_ctx.hosts = globalconf.hosts;
	int fd = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if (fd < 0) {
		w->failed = 1;
		return NULL;
	}
	int one = 1;
	if (setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one) != 0 ||
	    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof one) != 0) {
		w->failed = 1;
		return NULL;
	}
	struct sockaddr_in addr;
	memset(&addr, 0, sizeof addr);
	addr.sin_family = AF_INET;
	addr.sin_port = htons((uint16_t)listen_port);
	addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0 || listen(fd, 1024) != 0) {
		w->failed = 1;
		return NULL;
	}
	h2o_socket_t *listener = h2o_evloop_socket_create(w->loop, fd, 0);
	if (listener == NULL) {
		w->failed = 1;
		return NULL;
	}
	listener->data = w;
	h2o_socket_read_start(listener, on_accept);
	for (;;) {
		if (h2o_evloop_run(w->loop, -1) == 0)
			continue;
		if (errno == EINTR)
			continue;
		break;
	}
	return NULL;
}

int main(int argc, char **argv)
{
	listen_port = 8080;
	int loops = 1;
	for (int i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--port") == 0 || strcmp(argv[i], "--loops") == 0) {
			if (i + 1 >= argc) {
				fprintf(stderr, "usage: h2o --port <n> --loops <n|0=all>\n");
				return 2;
			}
			char *end = NULL;
			long value = strtol(argv[++i], &end, 10);
			if (end == argv[i] || *end != '\0') {
				fprintf(stderr, "bad integer: %s\n", argv[i]);
				return 2;
			}
			if (strcmp(argv[i - 1], "--port") == 0)
				listen_port = (int)value;
			else
				loops = (int)value;
		} else {
			fprintf(stderr, "usage: h2o --port <n> --loops <n|0=all>\n");
			return 2;
		}
	}
	if (loops == 0) {
		long cores = sysconf(_SC_NPROCESSORS_ONLN);
		loops = cores > 0 ? (int)cores : 1;
	}
	if (listen_port < 1 || listen_port > 65535 || loops < 1) {
		fprintf(stderr, "usage: h2o --port <n> --loops <n|0=all>\n");
		return 2;
	}
	for (size_t i = 0; i < sizeof file_body; i++)
		file_body[i] = (char)('a' + (i % 26));
	h2o_config_init(&globalconf);
	hostconf_g = h2o_config_register_host(&globalconf, h2o_iovec_init("127.0.0.1", 9),
					      (uint16_t)listen_port);
	h2o_pathconf_t *pathconf = h2o_config_register_path(hostconf_g, "/", 0);
	BenchHandler *handler = (BenchHandler *)h2o_create_handler(pathconf, sizeof *handler);
	handler->super.on_req = on_req;
	Worker *workers = calloc((size_t)loops, sizeof *workers);
	pthread_t *threads = calloc((size_t)loops, sizeof *threads);
	if (workers == NULL || threads == NULL)
		return 1;
	for (int i = 0; i < loops; i++) {
		if (pthread_create(&threads[i], NULL, worker_main, &workers[i]) != 0)
			return 1;
	}
	for (int i = 0; i < loops; i++)
		(void)pthread_join(threads[i], NULL);
	for (int i = 0; i < loops; i++) {
		if (workers[i].failed)
			return 1;
	}
	return 0;
}
