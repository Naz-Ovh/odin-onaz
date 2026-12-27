// Hono on Bun server of the cross-framework benchmark: the same routes and
// bodies as the ono, Bun and Go servers in ../ .
// Run: bun server.js --port <n> --loops <n>   (hono must already be installed;
// this runner installs nothing. WebSocket uses @hono/bun when it is present.)

import { Hono } from "hono";
import { cors } from "hono/cors";
import { requestId } from "hono/request-id";
import { timing } from "hono/timing";

const ROOT = "Hello, World!";
const TEXT_HEADERS = { "Content-Type": "text/plain; charset=utf-8" };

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

const app = new Hono();

app.get("/", (c) => c.body(ROOT, 200, TEXT_HEADERS));
app.get("/static", (c) => c.body(ROOT, 200, TEXT_HEADERS));

app.get("/user/:id", (c) => c.json({ id: c.req.param("id"), name: "user" }));

app.post("/json", async (c) => {
  let value;
  try {
    value = await c.req.json();
  } catch {
    return c.body("invalid json", 400, TEXT_HEADERS);
  }
  if (!validUser(value)) return c.body("invalid json", 400, TEXT_HEADERS);
  return c.json({ name: value.name, age: value.age });
});

app.get("/file", (c) =>
  c.body(fileBody, 200, { "Content-Type": "application/octet-stream" })
);

// The /mw route: the root body behind request id, CORS and timing middleware.
app.use("/mw", requestId(), cors(), timing());
app.get("/mw", (c) => c.body(ROOT, 200, TEXT_HEADERS));

async function main() {
  let adapter = null;
  try {
    adapter = await import("@hono/bun");
  } catch {
    adapter = null; // Fall back to a manual Bun upgrade below.
  }

  let serveOptions;
  if (adapter && typeof adapter.upgradeWebSocket === "function" && adapter.websocket) {
    app.get(
      "/ws",
      adapter.upgradeWebSocket(() => ({
        onMessage(event, ws) {
          try {
            ws.send(event.data);
          } catch {
            // The peer is gone; nothing to echo to.
          }
        },
      }))
    );
    serveOptions = { fetch: app.fetch, websocket: adapter.websocket };
  } else {
    serveOptions = {
      fetch(req, srv) {
        const url = new URL(req.url);
        if (url.pathname === "/ws" && srv.upgrade(req)) {
          return;
        }
        return app.fetch(req, srv);
      },
      websocket: {
        message(ws, message) {
          ws.send(message);
        },
      },
    };
  }

  const server = Bun.serve({
    hostname: "127.0.0.1",
    port,
    reusePort: true,
    ...serveOptions,
  });
  console.log("listening 127.0.0.1:" + server.port);
}

main();
