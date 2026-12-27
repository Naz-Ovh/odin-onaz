// Drogon server of the cross-framework benchmark: the same routes and bodies
// as the ono, Bun and Go servers in ../ . registerHandler routes, a
// WebSocketController echo, jsoncpp only to validate POST /json (the answer
// is written by hand so the key order matches), logging off.

#include <drogon/WebSocketController.h>
#include <drogon/drogon.h>
#include <json/json.h>
#include <trantor/utils/Logger.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <functional>
#include <memory>
#include <string>
#include <string_view>
#include <thread>

using namespace drogon;

namespace {

constexpr std::string_view ROOT = "Hello, World!";
constexpr const char *TEXT_CT = "text/plain; charset=utf-8";
constexpr const char *JSON_CT = "application/json";
constexpr const char *FILE_CT = "application/octet-stream";

std::string file_body;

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
	for (int half = 0; half < 2; half++)
	{
		uint64_t v = next_random();
		for (int i = 0; i < 16; i++)
			out[half * 16 + i] = hexd[(v >> (60 - 4 * i)) & 0xf];
	}
	out[32] = '\0';
}

// Appends in as a quoted JSON string.
void escape_append(std::string &out, std::string_view in)
{
	static constexpr char hexd[] = "0123456789abcdef";
	out.push_back('"');
	for (char ch : in)
	{
		auto c = static_cast<unsigned char>(ch);
		switch (c)
		{
		case '"':
			out.append("\\\"");
			break;
		case '\\':
			out.append("\\\\");
			break;
		case '\b':
			out.append("\\b");
			break;
		case '\f':
			out.append("\\f");
			break;
		case '\n':
			out.append("\\n");
			break;
		case '\r':
			out.append("\\r");
			break;
		case '\t':
			out.append("\\t");
			break;
		default:
			if (c < 0x20)
			{
				out.append("\\u00");
				out.push_back(hexd[c >> 4]);
				out.push_back(hexd[c & 0xf]);
			}
			else
			{
				out.push_back(static_cast<char>(c));
			}
			break;
		}
	}
	out.push_back('"');
}

// text_response builds an answer with an exact content type.
HttpResponsePtr text_response(std::string body, const char *ct, HttpStatusCode status = k200OK)
{
	auto resp = HttpResponse::newHttpResponse(status, CT_TEXT_PLAIN);
	resp->setContentTypeCodeAndCustomString(CT_TEXT_PLAIN, std::string_view(ct));
	resp->setBody(std::move(body));
	return resp;
}

// json_response builds a JSON answer with an exact content type.
HttpResponsePtr json_response(std::string body)
{
	auto resp = HttpResponse::newHttpResponse(k200OK, CT_APPLICATION_JSON);
	resp->setContentTypeCodeAndCustomString(CT_APPLICATION_JSON, std::string_view(JSON_CT));
	resp->setBody(std::move(body));
	return resp;
}

// parse_name_age validates {"name":string,"age":int} with jsoncpp, strictly:
// comments off, nothing after the object, both fields present and typed.
bool parse_name_age(std::string_view body, std::string &name, long long &age)
{
	thread_local std::unique_ptr<Json::CharReader> reader = [] {
		Json::CharReaderBuilder builder;
		builder["allowComments"] = false;
		builder["strictRoot"] = true;
		builder["failIfExtra"] = true;
		return std::unique_ptr<Json::CharReader>(builder.newCharReader());
	}();
	Json::Value root;
	std::string errors;
	if (!reader->parse(body.data(), body.data() + body.size(), &root, &errors))
		return false;
	if (!root.isObject() || !root.isMember("name") || !root.isMember("age"))
		return false;
	const Json::Value &name_value = root["name"];
	const Json::Value &age_value = root["age"];
	if (!name_value.isString() || !age_value.isInt())
		return false;
	name = name_value.asString();
	age = age_value.asInt();
	return name.size() >= 1 && name.size() <= 64 && age >= 0 && age <= 120;
}

void hello(const HttpRequestPtr &, std::function<void(const HttpResponsePtr &)> &&callback)
{
	callback(text_response(std::string(ROOT), TEXT_CT));
}

// fixed answers with one response per thread that drogon may keep rendered.
void fixed(const HttpRequestPtr &, std::function<void(const HttpResponsePtr &)> &&callback)
{
	thread_local HttpResponsePtr resp = [] {
		auto made = text_response(std::string(ROOT), TEXT_CT);
		made->setExpiredTime(0);
		return made;
	}();
	callback(resp);
}

void user(const HttpRequestPtr &,
		  std::function<void(const HttpResponsePtr &)> &&callback,
		  const std::string &id)
{
	std::string body = "{\"id\":";
	escape_append(body, id);
	body.append(",\"name\":\"user\"}");
	callback(json_response(std::move(body)));
}

void json_echo(const HttpRequestPtr &req, std::function<void(const HttpResponsePtr &)> &&callback)
{
	std::string name;
	long long age = 0;
	if (!parse_name_age(req->getBody(), name, age))
	{
		callback(text_response("invalid json", TEXT_CT, k400BadRequest));
		return;
	}
	std::string body = "{\"name\":";
	escape_append(body, name);
	body.append(",\"age\":");
	body.append(std::to_string(age));
	body.push_back('}');
	callback(json_response(std::move(body)));
}

void file(const HttpRequestPtr &, std::function<void(const HttpResponsePtr &)> &&callback)
{
	auto resp = HttpResponse::newHttpResponse(k200OK, CT_APPLICATION_OCTET_STREAM);
	resp->setContentTypeCodeAndCustomString(CT_APPLICATION_OCTET_STREAM, std::string_view(FILE_CT));
	resp->setBody(file_body);
	callback(resp);
}

void mw(const HttpRequestPtr &, std::function<void(const HttpResponsePtr &)> &&callback)
{
	auto start = std::chrono::steady_clock::now();
	auto resp = text_response(std::string(ROOT), TEXT_CT);
	char id[33];
	format_request_id(id);
	resp->addHeader("X-Request-Id", std::string(id, 32));
	resp->addHeader("Access-Control-Allow-Origin", "*");
	auto us = std::chrono::duration_cast<std::chrono::microseconds>(
		std::chrono::steady_clock::now() - start).count();
	char us_buf[24];
	std::snprintf(us_buf, sizeof us_buf, "%lld", static_cast<long long>(us));
	resp->addHeader("X-Response-Time-Us", us_buf);
	char ms_buf[40];
	std::snprintf(ms_buf, sizeof ms_buf, "total;dur=%.3f", static_cast<double>(us) / 1000.0);
	resp->addHeader("Server-Timing", ms_buf);
	callback(resp);
}

} // namespace

// WebSocket echo controller for /ws. It stays at global scope, like the
// Drogon examples, so reflection registers it by its plain class name.
class WsEcho : public drogon::WebSocketController<WsEcho>
{
  public:
	void handleNewMessage(const drogon::WebSocketConnectionPtr &conn,
						  std::string &&message,
						  const drogon::WebSocketMessageType &type) override
	{
		if (type == drogon::WebSocketMessageType::Text || type == drogon::WebSocketMessageType::Binary)
			conn->send(message.data(), message.size(), type);
	}
	void handleConnectionClosed(const drogon::WebSocketConnectionPtr &) override {}
	void handleNewConnection(const drogon::HttpRequestPtr &, const drogon::WebSocketConnectionPtr &) override {}

	WS_PATH_LIST_BEGIN
	WS_PATH_ADD("/ws", drogon::Get);
	WS_PATH_LIST_END
};

int main(int argc, char **argv)
{
	int port = 8080;
	int loops = 1;
	for (int i = 1; i < argc; i++)
	{
		if (std::strcmp(argv[i], "--port") == 0 || std::strcmp(argv[i], "--loops") == 0)
		{
			if (i + 1 >= argc)
			{
				std::fprintf(stderr, "usage: drogon --port <n> --loops <n|0=all>\n");
				return 2;
			}
			char *end = nullptr;
			long value = std::strtol(argv[++i], &end, 10);
			if (end == argv[i] || *end != '\0')
			{
				std::fprintf(stderr, "bad integer: %s\n", argv[i]);
				return 2;
			}
			if (std::strcmp(argv[i - 1], "--port") == 0)
				port = static_cast<int>(value);
			else
				loops = static_cast<int>(value);
		}
		else
		{
			std::fprintf(stderr, "usage: drogon --port <n> --loops <n|0=all>\n");
			return 2;
		}
	}
	if (loops == 0)
		loops = static_cast<int>(std::thread::hardware_concurrency());
	if (port < 1 || port > 65535 || loops < 1)
	{
		std::fprintf(stderr, "usage: drogon --port <n> --loops <n|0=all>\n");
		return 2;
	}
	file_body.resize(64 * 1024);
	for (size_t i = 0; i < file_body.size(); i++)
		file_body[i] = static_cast<char>('a' + i % 26);

	auto &app = drogon::app();
	app.registerHandler("/", &hello, {Get});
	app.registerHandler("/static", &fixed, {Get});
	app.registerHandler("/user/{id}", &user, {Get});
	app.registerHandler("/json", &json_echo, {Post});
	app.registerHandler("/file", &file, {Get});
	app.registerHandler("/mw", &mw, {Get});
	app.setThreadNum(static_cast<size_t>(loops));
	app.setLogLevel(trantor::Logger::LogLevel::kFatal);
	app.addListener("127.0.0.1", port);
	app.run();
	return 0;
}
