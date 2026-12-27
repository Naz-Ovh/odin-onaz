// Bun.serve server of the cross-framework benchmark: the same routes and
// bodies as the ono, Hono and Go servers in ../ .
// Run: bun server.js --port <n> --loops <n>   (--loops is accepted for symmetry;
// with several processes the runner relies on reusePort below).

const ROOT = "Hello, World!";
const TEXT_HEADERS = { "Content-Type": "text/plain; charset=utf-8" };
// Response.json alone would add a charset, which the other servers do not send.
const JSON_INIT = { headers: { "Content-Type": "application/json" } };

function argValue(name, fallback) {
  const at = Bun.argv.indexOf(name);
  if (at < 0 || at + 1 >= Bun.argv.length) return fallback;
  const value = Number(Bun.argv[at + 1]);
  return Number.isFinite(value) ? value : fallback;
}

const port = argValue("--port", 8080);
argValue("--loops", 1); // One Bun process serves one loop; the runner starts more.

const fileBody = new Uint8Array(64 * 1024);
for (let i = 0; i < fileBody.length; i++) {
  fileBody[i] = 97 + (i % 26);
}

// Bun answers a ready Response in a route without running JavaScript.
const staticResponse = new Response(ROOT, { headers: TEXT_HEADERS });
const FILE_HEADERS = { "Content-Type": "application/octet-stream" };

function invalidJson() {
  return new Response("invalid json", { status: 400, headers: TEXT_HEADERS });
}

function validUser(value) {
  return (
    value !== null &&
    typeof value === "object" &&
    typeof value.name === "string" &&
    value.name.length >= 1 &&
    value.name.length <= 64 &&
    Number.isInteger(value.age) &&
    value.age >= 0 &&
    value.age <= 120
  );
}

async function postJson(req) {
  let value;
  try {
    value = await req.json();
  } catch {
    return invalidJson();
  }
  if (!validUser(value)) return invalidJson();
  return Response.json({ name: value.name, age: value.age }, JSON_INIT);
}

// The /mw route: the root body behind a request id, CORS and timing headers.
function mwRoot() {
  const start = performance.now();
  const headers = new Headers(TEXT_HEADERS);
  headers.set("X-Request-Id", crypto.randomUUID());
  headers.set("Access-Control-Allow-Origin", "*");
  const micros = Math.round((performance.now() - start) * 1000);
  headers.set("X-Response-Time-Us", String(micros));
  headers.set("Server-Timing", "total;dur=" + (micros / 1000).toFixed(3));
  return new Response(ROOT, { headers });
}

const server = Bun.serve({
  hostname: "127.0.0.1",
  port,
  reusePort: true,
  routes: {
    "/": () => new Response(ROOT, { headers: TEXT_HEADERS }),
    "/static": staticResponse,
    "/user/:id": (req) =>
      Response.json({ id: req.params.id, name: "user" }, JSON_INIT),
    "/json": { POST: postJson },
    "/file": () => new Response(fileBody, { headers: FILE_HEADERS }),
    "/mw": mwRoot,
  },
  fetch(req, srv) {
    const url = new URL(req.url);
    if (url.pathname === "/ws" && srv.upgrade(req)) {
      return;
    }
    return new Response("Not Found", { status: 404, headers: TEXT_HEADERS });
  },
  websocket: {
    message(ws, message) {
      ws.send(message);
    },
  },
});

console.log("listening 127.0.0.1:" + server.port);
