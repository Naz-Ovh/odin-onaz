/* The bare C server of the cross-framework benchmark: only epoll, recv and
 * send, one loop thread per --loops value on SO_REUSEPORT listeners. It answers
 * GET / and GET /static with the same prebuilt response. The Odin twin in
 * ../bare_odin uses the same 16-byte scan for the end of a request head. */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#if defined(__SSE2__)
#include <emmintrin.h>
#endif

#define IN_CAP 8192
#define OUT_CAP (1 << 20)
#define MAX_FD (1 << 20)

static char ans[256];
static int ans_len;
static int port_no;
static _Atomic int worker_failures;

/* One accepted connection with its input leftover and pending output. */
typedef struct {
	int fd;
	int in_len;
	int out_len;
	int out_off;
	int want_out;
	char in_buf[IN_CAP];
	char out_buf[OUT_CAP];
} Conn;

/* Returns the index just past the next blank line, or -1. The 16-byte loads
 * happen only when 16 bytes remain; the terminator check is bounds-guarded. */
static int find_header_end(const char *data, size_t len, size_t from)
{
	size_t i = from;
	while (i + 4 <= len) {
		if (i + 16 <= len) {
#if defined(__SSE2__)
			__m128i v = _mm_loadu_si128((const __m128i *)(data + i));
			__m128i r = _mm_set1_epi8('\r');
			uint32_t m = (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(v, r));
			if (m == 0) {
				i += 16;
				continue;
			}
			i += (size_t)__builtin_ctz(m);
#else
			const char *p = memchr(data + i, '\r', 16);
			if (p == NULL) {
				i += 16;
				continue;
			}
			i += (size_t)(p - (data + i));
#endif
		}
		if (i + 4 <= len && memcmp(data + i, "\r\n\r\n", 4) == 0)
			return (int)(i + 4);
		i++;
	}
	return -1;
}

/* Rewrites the epoll interest when it changes. Returns 0 on success. */
static int mod_events(int ep, Conn *c, int want_out)
{
	if (c->want_out == want_out)
		return 0;
	c->want_out = want_out;
	struct epoll_event ev;
	memset(&ev, 0, sizeof ev);
	ev.events = EPOLLIN | (want_out ? EPOLLOUT : 0);
	ev.data.fd = c->fd;
	return epoll_ctl(ep, EPOLL_CTL_MOD, c->fd, &ev);
}

/* Sends pending output until it drains or the socket refuses more. */
static int flush_conn(int ep, Conn *c)
{
	while (c->out_off < c->out_len) {
		ssize_t n = send(c->fd, c->out_buf + c->out_off,
				 (size_t)(c->out_len - c->out_off), MSG_NOSIGNAL);
		if (n < 0 && errno == EAGAIN)
			return mod_events(ep, c, 1);
		if (n <= 0)
			return -1;
		c->out_off += (int)n;
	}
	c->out_off = 0;
	c->out_len = 0;
	return mod_events(ep, c, 0);
}

/* Answers every complete head in the input buffer. Returns bytes consumed,
 * or -1 when the connection must close (*dead set to 1 in that case). */
static int drain_requests(int ep, Conn *c, int *dead)
{
	int consumed = 0;
	for (;;) {
		int end = find_header_end(c->in_buf, (size_t)c->in_len, (size_t)consumed);
		if (end < 0)
			return consumed;
		if (end - consumed < 5 || memcmp(c->in_buf + consumed, "GET /", 5) != 0) {
			*dead = 1;
			return consumed;
		}
		if (c->out_len + ans_len > OUT_CAP) {
			if (flush_conn(ep, c) != 0) {
				*dead = 1;
				return consumed;
			}
			if (c->out_len + ans_len > OUT_CAP) {
				*dead = 1;
				return consumed;
			}
		}
		memcpy(c->out_buf + c->out_len, ans, (size_t)ans_len);
		c->out_len += ans_len;
		consumed = end;
	}
}

/* Receives until a read is not full, answering complete heads. */
static int read_conn(int ep, Conn *c)
{
	for (;;) {
		if (c->in_len == IN_CAP)
			return -1;
		ssize_t room = IN_CAP - c->in_len;
		ssize_t n = recv(c->fd, c->in_buf + c->in_len, (size_t)room, 0);
		if (n < 0 && errno == EAGAIN)
			break;
		if (n <= 0)
			return -1;
		c->in_len += (int)n;
		int dead = 0;
		int consumed = drain_requests(ep, c, &dead);
		if (dead)
			return -1;
		if (consumed > 0) {
			memmove(c->in_buf, c->in_buf + consumed, (size_t)(c->in_len - consumed));
			c->in_len -= consumed;
		}
		if (n < room)
			break;
	}
	if (c->out_off < c->out_len)
		return flush_conn(ep, c);
	return 0;
}

/* Removes a connection from epoll, the fd table and the heap. */
static void close_conn(int ep, Conn **conns, size_t cap, Conn *c)
{
	(void)epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
	(void)close(c->fd);
	if ((size_t)c->fd < cap)
		conns[c->fd] = NULL;
	free(c);
}

/* Grows the fd table so slot fd exists. Returns 0 on success. */
static int ensure_slots(Conn ***pconns, size_t *pcap, int fd)
{
	if ((size_t)fd < *pcap)
		return 0;
	size_t cap = *pcap ? *pcap : 1024;
	while (cap <= (size_t)fd)
		cap *= 2;
	Conn **grown = realloc(*pconns, cap * sizeof *grown);
	if (grown == NULL)
		return -1;
	memset(grown + *pcap, 0, (cap - *pcap) * sizeof *grown);
	*pconns = grown;
	*pcap = cap;
	return 0;
}

/* Accepts every pending connection on the listener. */
static void accept_all(int ep, int ls, Conn ***pconns, size_t *pcap)
{
	int one = 1;
	for (;;) {
		int fd = accept4(ls, NULL, NULL, SOCK_NONBLOCK);
		if (fd < 0) {
			if (errno == EINTR)
				continue;
			return;
		}
		if (fd >= MAX_FD || ensure_slots(pconns, pcap, fd) != 0) {
			(void)close(fd);
			continue;
		}
		if (setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one) != 0) {
			(void)close(fd);
			continue;
		}
		Conn *c = calloc(1, sizeof *c);
		if (c == NULL) {
			(void)close(fd);
			continue;
		}
		c->fd = fd;
		struct epoll_event ev;
		memset(&ev, 0, sizeof ev);
		ev.events = EPOLLIN;
		ev.data.fd = fd;
		if (epoll_ctl(ep, EPOLL_CTL_ADD, fd, &ev) != 0) {
			free(c);
			(void)close(fd);
			continue;
		}
		(*pconns)[fd] = c;
	}
}

/* Runs one epoll loop on its own SO_REUSEPORT listener. */
static void *worker_main(void *arg)
{
	(void)arg;
	int ls = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK, 0);
	if (ls < 0) {
		atomic_fetch_add(&worker_failures, 1);
		return NULL;
	}
	int one = 1;
	if (setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one) != 0 ||
	    setsockopt(ls, SOL_SOCKET, SO_REUSEPORT, &one, sizeof one) != 0) {
		atomic_fetch_add(&worker_failures, 1);
		return NULL;
	}
	struct sockaddr_in addr;
	memset(&addr, 0, sizeof addr);
	addr.sin_family = AF_INET;
	addr.sin_port = htons((uint16_t)port_no);
	addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (bind(ls, (struct sockaddr *)&addr, sizeof addr) != 0 || listen(ls, 1024) != 0) {
		atomic_fetch_add(&worker_failures, 1);
		return NULL;
	}
	int ep = epoll_create1(0);
	if (ep < 0) {
		atomic_fetch_add(&worker_failures, 1);
		return NULL;
	}
	struct epoll_event ev;
	memset(&ev, 0, sizeof ev);
	ev.events = EPOLLIN;
	ev.data.fd = ls;
	if (epoll_ctl(ep, EPOLL_CTL_ADD, ls, &ev) != 0) {
		atomic_fetch_add(&worker_failures, 1);
		return NULL;
	}
	Conn **conns = NULL;
	size_t cap = 0;
	struct epoll_event events[256];
	for (;;) {
		int n = epoll_wait(ep, events, 256, -1);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			continue;
		}
		for (int i = 0; i < n; i++) {
			int fd = events[i].data.fd;
			if (fd == ls) {
				accept_all(ep, ls, &conns, &cap);
				continue;
			}
			if ((size_t)fd >= cap)
				continue;
			Conn *c = conns[fd];
			if (c == NULL)
				continue;
			int dead = 0;
			if (events[i].events & EPOLLOUT) {
				if (c->out_off < c->out_len && flush_conn(ep, c) != 0)
					dead = 1;
			}
			if (!dead && (events[i].events & (EPOLLIN | EPOLLERR | EPOLLHUP))) {
				if (read_conn(ep, c) != 0)
					dead = 1;
			}
			if (dead)
				close_conn(ep, conns, cap, c);
		}
	}
	return NULL;
}

/* Renders the one response every request gets, Date included. */
static void build_answer(void)
{
	time_t now = time(NULL);
	struct tm g;
	gmtime_r(&now, &g);
	char date[64];
	(void)strftime(date, sizeof date, "%a, %d %b %Y %H:%M:%S GMT", &g);
	ans_len = snprintf(ans, sizeof ans,
			   "HTTP/1.1 200 OK\r\nDate: %s\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 13\r\n\r\nHello, World!",
			   date);
}

int main(int argc, char **argv)
{
	port_no = 8080;
	int loops = 1;
	for (int i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--port") == 0 || strcmp(argv[i], "--loops") == 0) {
			if (i + 1 >= argc) {
				fprintf(stderr, "usage: bare_c --port <n> --loops <n|0=all>\n");
				return 2;
			}
			char *end = NULL;
			long value = strtol(argv[++i], &end, 10);
			if (end == argv[i] || *end != '\0') {
				fprintf(stderr, "bad integer: %s\n", argv[i]);
				return 2;
			}
			if (strcmp(argv[i - 1], "--port") == 0)
				port_no = (int)value;
			else
				loops = (int)value;
		} else {
			fprintf(stderr, "usage: bare_c --port <n> --loops <n|0=all>\n");
			return 2;
		}
	}
	if (loops == 0) {
		long cores = sysconf(_SC_NPROCESSORS_ONLN);
		loops = cores > 0 ? (int)cores : 1;
	}
	if (port_no < 1 || port_no > 65535 || loops < 1) {
		fprintf(stderr, "usage: bare_c --port <n> --loops <n|0=all>\n");
		return 2;
	}
	build_answer();
	pthread_t *threads = calloc((size_t)loops, sizeof *threads);
	if (threads == NULL)
		return 1;
	for (int i = 0; i < loops; i++) {
		if (pthread_create(&threads[i], NULL, worker_main, NULL) != 0)
			return 1;
	}
	for (int i = 0; i < loops; i++)
		(void)pthread_join(threads[i], NULL);
	return atomic_load(&worker_failures) > 0 ? 1 : 0;
}
