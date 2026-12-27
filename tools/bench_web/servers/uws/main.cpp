// uWebSockets server of the cross-framework benchmark: the same routes and
// bodies as the ono, Bun and Go servers in ../ . No TLS, JSON by hand with
// the same strictness as the Go server (both fields present, name 1-64
// bytes, age an integer in 0-120, nothing trailing), one App per thread on
// a SO_REUSEPORT listener.

#include "App.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace {

constexpr std::string_view ROOT = "Hello, World!";
constexpr std::string_view TEXT_CT = "text/plain; charset=utf-8";
constexpr std::string_view JSON_CT = "application/json";
constexpr std::string_view FILE_CT = "application/octet-stream";

std::string file_body;
std::atomic<int> listen_failures{0};

// splitmix64 on a thread-local state: unique request ids without locking.
uint64_t next_random()
{
	thread_local uint64_t state = [] {
		uint64_t seed = static_cast<uint64_t>(
			std::chrono::steady_clock::now().time_since_epoch().count());
		seed ^= static_cast<uint64_t>(std::hash<std::thread::id>{}(std::this_thread::get_id()));
		return seed ? seed : 0x9e3779b97f4a7c15ULL;
	}();
	state += 0x9e3779b97f4a7c15ULL;
	uint64_t z = state;
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
	z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
	return z ^ (z >> 31);
}

// format_request_id writes 32 lower-case hex digits plus a NUL.
void format_request_id(char out[33])
{
	static constexpr char hexd[] = "0123456789abcdef";
	for (int half = 0; half < 2; half++) {
		uint64_t v = next_random();
		for (int i = 0; i < 16; i++)
			out[half * 16 + i] = hexd[(v >> (60 - 4 * i)) & 0xf];
	}
	out[32] = '\0';
}

// ---- hand JSON: strict like Go's encoding/json into (string, int) ----

struct JParser {
	const char *s;
	size_t len;
	size_t pos;
};

void j_skip_ws(JParser &p)
{
	while (p.pos < p.len && (p.s[p.pos] == ' ' || p.s[p.pos] == '\t' || p.s[p.pos] == '\n' || p.s[p.pos] == '\r'))
		p.pos++;
}

bool j_hex4(JParser &p, uint32_t &cp)
{
	if (p.len - p.pos < 4)
		return false;
	cp = 0;
	for (int i = 0; i < 4; i++) {
		char c = p.s[p.pos++];
		cp <<= 4;
		if (c >= '0' && c <= '9')
			cp |= static_cast<uint32_t>(c - '0');
		else if (c >= 'a' && c <= 'f')
			cp |= static_cast<uint32_t>(c - 'a' + 10);
		else if (c >= 'A' && c <= 'F')
			cp |= static_cast<uint32_t>(c - 'A' + 10);
		else
			return false;
	}
	return true;
}

// Decodes one JSON string (already at the opening quote). Stores at most cap
// bytes in out but always counts the full decoded length in *out_len.
bool j_parse_string(JParser &p, char *out, size_t cap, size_t *out_len)
{
	if (p.pos >= p.len || p.s[p.pos] != '"')
		return false;
	p.pos++;
	size_t total = 0;
	auto emit = [&](char c) {
		if (out != nullptr && total < cap)
			out[total] = c;
		total++;
	};
	auto emit_cp = [&](uint32_t cp) {
		if (cp < 0x80) {
			emit(static_cast<char>(cp));
		} else if (cp < 0x800) {
			emit(static_cast<char>(0xc0 | (cp >> 6)));
			emit(static_cast<char>(0x80 | (cp & 0x3f)));
		} else if (cp < 0x10000) {
			emit(static_cast<char>(0xe0 | (cp >> 12)));
			emit(static_cast<char>(0x80 | ((cp >> 6) & 0x3f)));
			emit(static_cast<char>(0x80 | (cp & 0x3f)));
		} else {
			emit(static_cast<char>(0xf0 | (cp >> 18)));
			emit(static_cast<char>(0x80 | ((cp >> 12) & 0x3f)));
			emit(static_cast<char>(0x80 | ((cp >> 6) & 0x3f)));
			emit(static_cast<char>(0x80 | (cp & 0x3f)));
		}
	};
	while (p.pos < p.len) {
		auto c = static_cast<unsigned char>(p.s[p.pos++]);
		if (c == '"') {
			*out_len = total;
			return true;
		}
		if (c < 0x20)
			return false;
		if (c == '\\') {
			if (p.pos >= p.len)
				return false;
			char e = p.s[p.pos++];
			switch (e) {
			case '"': emit('"'); break;
			case '\\': emit('\\'); break;
			case '/': emit('/'); break;
			case 'b': emit('\b'); break;
			case 'f': emit('\f'); break;
			case 'n': emit('\n'); break;
			case 'r': emit('\r'); break;
			case 't': emit('\t'); break;
			case 'u': {
				uint32_t cp = 0;
				if (!j_hex4(p, cp))
					return false;
				if (cp >= 0xd800 && cp <= 0xdbff) {
					if (p.len - p.pos < 2 || p.s[p.pos] != '\\' || p.s[p.pos + 1] != 'u')
						return false;
					p.pos += 2;
					uint32_t lo = 0;
					if (!j_hex4(p, lo) || lo < 0xdc00 || lo > 0xdfff)
						return false;
					cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
				} else if (cp >= 0xdc00 && cp <= 0xdfff) {
					return false;
				}
				emit_cp(cp);
				break;
			}
			default:
				return false;
			}
		} else if (c < 0x80) {
			emit(static_cast<char>(c));
		} else {
			// Validate one multi-byte UTF-8 sequence, copying it verbatim.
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
				return false;
			}
			emit(static_cast<char>(c));
			for (int i = 0; i < extra; i++) {
				if (p.pos >= p.len)
					return false;
				auto cc = static_cast<unsigned char>(p.s[p.pos++]);
				if ((cc & 0xc0) != 0x80)
					return false;
				cp = (cp << 6) | (cc & 0x3f);
				emit(static_cast<char>(cc));
			}
			if (cp < minv || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff))
				return false;
		}
	}
	return false;
}

// Parses an integer token. Fraction/exponent forms are rejected, like Go
// unmarshaling a non-integer number into an int field.
bool j_parse_int(JParser &p, long long &out)
{
	j_skip_ws(p);
	bool neg = false;
	if (p.pos < p.len && p.s[p.pos] == '-') {
		neg = true;
		p.pos++;
	}
	if (p.pos >= p.len || p.s[p.pos] < '0' || p.s[p.pos] > '9')
		return false;
	uint64_t mag = 0;
	bool huge = false;
	if (p.s[p.pos] == '0') {
		p.pos++;
		if (p.pos < p.len && p.s[p.pos] >= '0' && p.s[p.pos] <= '9')
			return false;
	} else {
		while (p.pos < p.len && p.s[p.pos] >= '0' && p.s[p.pos] <= '9') {
			uint64_t d = static_cast<uint64_t>(p.s[p.pos++] - '0');
			if (mag > (UINT64_MAX - d) / 10)
				huge = true;
			else
				mag = mag * 10 + d;
		}
	}
	if (p.pos < p.len && (p.s[p.pos] == '.' || p.s[p.pos] == 'e' || p.s[p.pos] == 'E'))
		return false;
	if (huge || mag > 1000000000ULL) {
		out = neg ? -1000000001LL : 1000000001LL;
		return true;
	}
	out = neg ? -static_cast<long long>(mag) : static_cast<long long>(mag);
	return true;
}

// Validates (and skips) any JSON value, for unknown object fields.
bool j_skip_value(JParser &p, int depth)
{
	if (depth > 100)
		return false;
	j_skip_ws(p);
	if (p.pos >= p.len)
		return false;
	char c = p.s[p.pos];
	if (c == '"') {
		size_t n = 0;
		return j_parse_string(p, nullptr, 0, &n);
	}
	if (c == '{') {
		p.pos++;
		j_skip_ws(p);
		if (p.pos < p.len && p.s[p.pos] == '}') {
			p.pos++;
			return true;
		}
		for (;;) {
			j_skip_ws(p);
			size_t n = 0;
			if (!j_parse_string(p, nullptr, 0, &n))
				return false;
			j_skip_ws(p);
			if (p.pos >= p.len || p.s[p.pos] != ':')
				return false;
			p.pos++;
			if (!j_skip_value(p, depth + 1))
				return false;
			j_skip_ws(p);
			if (p.pos < p.len && p.s[p.pos] == ',') {
				p.pos++;
				continue;
			}
			if (p.pos < p.len && p.s[p.pos] == '}') {
				p.pos++;
				return true;
			}
			return false;
		}
	}
	if (c == '[') {
		p.pos++;
		j_skip_ws(p);
		if (p.pos < p.len && p.s[p.pos] == ']') {
			p.pos++;
			return true;
		}
		for (;;) {
			if (!j_skip_value(p, depth + 1))
				return false;
			j_skip_ws(p);
			if (p.pos < p.len && p.s[p.pos] == ',') {
				p.pos++;
				continue;
			}
			if (p.pos < p.len && p.s[p.pos] == ']') {
				p.pos++;
				return true;
			}
			return false;
		}
	}
	if (c == 't') {
		if (p.len - p.pos < 4 || std::memcmp(p.s + p.pos, "true", 4) != 0)
			return false;
		p.pos += 4;
		return true;
	}
	if (c == 'f') {
		if (p.len - p.pos < 5 || std::memcmp(p.s + p.pos, "false", 5) != 0)
			return false;
		p.pos += 5;
		return true;
	}
	if (c == 'n') {
		if (p.len - p.pos < 4 || std::memcmp(p.s + p.pos, "null", 4) != 0)
			return false;
		p.pos += 4;
		return true;
	}
	// Number grammar: -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?
	if (c == '-')
		p.pos++;
	if (p.pos >= p.len || p.s[p.pos] < '0' || p.s[p.pos] > '9')
		return false;
	if (p.s[p.pos] == '0') {
		p.pos++;
	} else {
		while (p.pos < p.len && p.s[p.pos] >= '0' && p.s[p.pos] <= '9')
			p.pos++;
	}
	if (p.pos < p.len && p.s[p.pos] == '.') {
		p.pos++;
		if (p.pos >= p.len || p.s[p.pos] < '0' || p.s[p.pos] > '9')
			return false;
		while (p.pos < p.len && p.s[p.pos] >= '0' && p.s[p.pos] <= '9')
			p.pos++;
	}
	if (p.pos < p.len && (p.s[p.pos] == 'e' || p.s[p.pos] == 'E')) {
		p.pos++;
		if (p.pos < p.len && (p.s[p.pos] == '+' || p.s[p.pos] == '-'))
			p.pos++;
		if (p.pos >= p.len || p.s[p.pos] < '0' || p.s[p.pos] > '9')
			return false;
		while (p.pos < p.len && p.s[p.pos] >= '0' && p.s[p.pos] <= '9')
			p.pos++;
	}
	return true;
}

// Validates {"name":string,"age":int} like the Go server. On success name
// holds the decoded bytes (at most cap stored) and *name_len its full length.
bool j_parse_body(std::string_view body, char *name, size_t cap, size_t *name_len, long long *age)
{
	JParser p{body.data(), body.size(), 0};
	j_skip_ws(p);
	if (p.pos >= p.len || p.s[p.pos] != '{')
		return false;
	p.pos++;
	bool has_name = false;
	bool has_age = false;
	long long age_value = 0;
	size_t decoded_len = 0;
	j_skip_ws(p);
	if (p.pos < p.len && p.s[p.pos] == '}') {
		p.pos++;
	} else {
		for (;;) {
			j_skip_ws(p);
			char key[64];
			size_t klen = 0;
			if (!j_parse_string(p, key, sizeof key, &klen))
				return false;
			j_skip_ws(p);
			if (p.pos >= p.len || p.s[p.pos] != ':')
				return false;
			p.pos++;
			bool is_name = klen == 4 && std::memcmp(key, "name", 4) == 0;
			bool is_age = klen == 3 && std::memcmp(key, "age", 3) == 0;
			if (is_name) {
				j_skip_ws(p);
				if (!j_parse_string(p, name, cap, &decoded_len))
					return false;
				has_name = true;
			} else if (is_age) {
				if (!j_parse_int(p, age_value))
					return false;
				has_age = true;
			} else if (!j_skip_value(p, 0)) {
				return false;
			}
			j_skip_ws(p);
			if (p.pos < p.len && p.s[p.pos] == ',') {
				p.pos++;
				continue;
			}
			if (p.pos < p.len && p.s[p.pos] == '}') {
				p.pos++;
				break;
			}
			return false;
		}
	}
	j_skip_ws(p);
	if (p.pos != p.len || !has_name || !has_age)
		return false;
	if (decoded_len < 1 || decoded_len > 64 || age_value < 0 || age_value > 120)
		return false;
	*name_len = decoded_len;
	*age = age_value;
	return true;
}

// Appends in as a quoted JSON string (the escapes Go's Marshal uses here).
void j_escape_append(std::string &out, std::string_view in)
{
	static constexpr char hexd[] = "0123456789abcdef";
	out.push_back('"');
	for (char ch : in) {
		auto c = static_cast<unsigned char>(ch);
		switch (c) {
		case '"': out.append("\\\""); break;
		case '\\': out.append("\\\\"); break;
		case '\b': out.append("\\b"); break;
		case '\f': out.append("\\f"); break;
		case '\n': out.append("\\n"); break;
		case '\r': out.append("\\r"); break;
		case '\t': out.append("\\t"); break;
		default:
			if (c < 0x20) {
				out.append("\\u00");
				out.push_back(hexd[c >> 4]);
				out.push_back(hexd[c & 0xf]);
			} else {
				out.push_back(static_cast<char>(c));
			}
			break;
		}
	}
	out.push_back('"');
}

// ---- routes ----

template <typename Res>
void reply_text(Res *res, std::string_view status, std::string_view body)
{
	res->writeStatus(status)->writeHeader("Content-Type", TEXT_CT);
	res->end(body);
}

// app_main runs one uWebSockets App on the port (threads are made in main).
void app_main(int port)
{
	struct PerSocketData {
	};
	uWS::App()
		.get("/", [](auto *res, auto *req) {
			(void)req;
			res->writeHeader("Content-Type", TEXT_CT);
			res->end(ROOT);
		})
		.get("/static", [](auto *res, auto *req) {
			(void)req;
			res->writeHeader("Content-Type", TEXT_CT);
			res->end(ROOT);
		})
		.get("/user/:id", [](auto *res, auto *req) {
			std::string body = "{\"id\":";
			j_escape_append(body, req->getParameter("id"));
			body.append(",\"name\":\"user\"}");
			res->writeHeader("Content-Type", JSON_CT);
			res->end(body);
		})
		.post("/json", [](auto *res, auto *req) {
			(void)req;
			auto buf = std::make_shared<std::string>();
			res->onData([res, buf](std::string_view chunk, bool is_fin) {
				if (!is_fin || !buf->empty())
					buf->append(chunk);
				if (!is_fin)
					return;
				std::string_view input = buf->empty() ? chunk : std::string_view(*buf);
				char name[65];
				size_t name_len = 0;
				long long age = 0;
				if (!j_parse_body(input, name, sizeof name, &name_len, &age)) {
					reply_text(res, "400 Bad Request", "invalid json");
					return;
				}
				std::string body = "{\"name\":";
				j_escape_append(body, std::string_view(name, name_len));
				body.append(",\"age\":");
				body.append(std::to_string(age));
				body.push_back('}');
				res->writeHeader("Content-Type", JSON_CT);
				res->end(body);
			});
			res->onAborted([]() {});
		})
		.get("/file", [](auto *res, auto *req) {
			(void)req;
			res->writeHeader("Content-Type", FILE_CT);
			res->end(file_body);
		})
		.get("/mw", [](auto *res, auto *req) {
			(void)req;
			auto start = std::chrono::steady_clock::now();
			char id[33];
			format_request_id(id);
			res->writeHeader("X-Request-Id", std::string_view(id, 32));
			res->writeHeader("Access-Control-Allow-Origin", "*");
			auto us = std::chrono::duration_cast<std::chrono::microseconds>(
				std::chrono::steady_clock::now() - start).count();
			char us_buf[24];
			std::snprintf(us_buf, sizeof us_buf, "%lld", static_cast<long long>(us));
			res->writeHeader("X-Response-Time-Us", us_buf);
			char ms_buf[40];
			std::snprintf(ms_buf, sizeof ms_buf, "total;dur=%.3f", static_cast<double>(us) / 1000.0);
			res->writeHeader("Server-Timing", ms_buf);
			res->writeHeader("Content-Type", TEXT_CT);
			res->end(ROOT);
		})
		.ws<PerSocketData>("/ws", {
			.message = [](auto *ws, std::string_view message, uWS::OpCode op) {
				ws->send(message, op);
			},
		})
		.listen(port, [](auto *listen_socket) {
			if (!listen_socket)
				listen_failures.fetch_add(1);
		})
		.run();
}

} // namespace

int main(int argc, char **argv)
{
	int port = 8080;
	int loops = 1;
	for (int i = 1; i < argc; i++) {
		if (std::strcmp(argv[i], "--port") == 0 || std::strcmp(argv[i], "--loops") == 0) {
			if (i + 1 >= argc) {
				std::fprintf(stderr, "usage: uws --port <n> --loops <n|0=all>\n");
				return 2;
			}
			char *end = nullptr;
			long value = std::strtol(argv[++i], &end, 10);
			if (end == argv[i] || *end != '\0') {
				std::fprintf(stderr, "bad integer: %s\n", argv[i]);
				return 2;
			}
			if (std::strcmp(argv[i - 1], "--port") == 0)
				port = static_cast<int>(value);
			else
				loops = static_cast<int>(value);
		} else {
			std::fprintf(stderr, "usage: uws --port <n> --loops <n|0=all>\n");
			return 2;
		}
	}
	if (loops == 0)
		loops = static_cast<int>(std::thread::hardware_concurrency());
	if (port < 1 || port > 65535 || loops < 1) {
		std::fprintf(stderr, "usage: uws --port <n> --loops <n|0=all>\n");
		return 2;
	}
	file_body.resize(64 * 1024);
	for (size_t i = 0; i < file_body.size(); i++)
		file_body[i] = static_cast<char>('a' + i % 26);
	std::vector<std::thread> threads;
	threads.reserve(static_cast<size_t>(loops));
	for (int i = 0; i < loops; i++)
		threads.emplace_back(app_main, port);
	for (auto &t : threads)
		t.join();
	return listen_failures.load() > 0 ? 1 : 0;
}
