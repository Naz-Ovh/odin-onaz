// Actix Web server of the cross-framework benchmark: the same routes and
// bodies as the ono, Bun and Go servers in ../ . actix-ws does the WebSocket
// echo; no logging middleware, release profile in Cargo.toml.

use std::cell::Cell;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use actix_web::{web, App, HttpRequest, HttpResponse, HttpServer};
use actix_ws::Message;
use futures_util::StreamExt as _;
use serde::Deserialize;

#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

const ROOT: &str = "Hello, World!";
const TEXT_CT: &str = "text/plain; charset=utf-8";
const JSON_CT: &str = "application/json";
const FILE_CT: &str = "application/octet-stream";
const FILE_BYTES: usize = 64 * 1024;

thread_local! {
    static SEED: Cell<u64> = Cell::new(0);
}

// splitmix64 mix: bijective, so consecutive sequence values stay unique.
fn splitmix64(state: &mut u64) -> u64 {
    *state = state.wrapping_add(0x9e37_79b9_7f4a_7c15);
    let mut z = *state;
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^ (z >> 31)
}

// request_id renders 32 lower-case hex digits, like the Go server.
fn request_id() -> String {
    SEED.with(|seed| {
        let mut state = seed.get();
        if state == 0 {
            let nanos = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos() as u64)
                .unwrap_or(0);
            state = nanos ^ (std::process::id() as u64) << 32;
            seed.set(state);
        }
        let mut out = String::with_capacity(32);
        for _ in 0..2 {
            // Each mixing step advances the state, so both halves differ.
            let v = splitmix64(&mut state);
            out.push_str(&format!("{v:016x}"));
        }
        // Keep the advanced state, so the next id on this thread differs.
        seed.set(state ^ 0x9e37_79b9_7f4a_7c15);
        out
    })
}

#[derive(Deserialize)]
struct JsonIn {
    name: Option<String>,
    age: Option<i64>,
}

async fn root() -> HttpResponse {
    HttpResponse::Ok().content_type(TEXT_CT).body(ROOT)
}

// user answers {"id":"<id>","name":"user"} with the id JSON-escaped.
async fn user(id: web::Path<String>) -> HttpResponse {
    let body = format!(
        "{{\"id\":{},\"name\":\"user\"}}",
        serde_json::to_string(&*id).unwrap_or_else(|_| "\"\"".to_string())
    );
    HttpResponse::Ok().content_type(JSON_CT).body(body)
}

// json_echo validates {"name":string,"age":int} and answers it back.
async fn json_echo(body: web::Bytes) -> HttpResponse {
    let parsed: Result<JsonIn, _> = serde_json::from_slice(&body);
    let value = match parsed {
        Ok(v) => v,
        Err(_) => return HttpResponse::BadRequest().content_type(TEXT_CT).body("invalid json"),
    };
    let (name, age) = match (value.name, value.age) {
        (Some(name), Some(age)) => (name, age),
        _ => return HttpResponse::BadRequest().content_type(TEXT_CT).body("invalid json"),
    };
    if name.len() < 1 || name.len() > 64 || !(0..=120).contains(&age) {
        return HttpResponse::BadRequest().content_type(TEXT_CT).body("invalid json");
    }
    let body = format!(
        "{{\"name\":{},\"age\":{age}}}",
        serde_json::to_string(&name).unwrap_or_else(|_| "\"\"".to_string())
    );
    HttpResponse::Ok().content_type(JSON_CT).body(body)
}

async fn file(data: web::Data<web::Bytes>) -> HttpResponse {
    HttpResponse::Ok()
        .content_type(FILE_CT)
        .body(data.get_ref().clone())
}

// mw answers the root body behind request id, CORS and timing headers.
async fn mw() -> HttpResponse {
    let start = Instant::now();
    let micros = start.elapsed().as_micros();
    HttpResponse::Ok()
        .content_type(TEXT_CT)
        .insert_header(("X-Request-Id", request_id()))
        .insert_header(("Access-Control-Allow-Origin", "*"))
        .insert_header(("X-Response-Time-Us", micros.to_string()))
        .insert_header(("Server-Timing", format!("total;dur={:.3}", micros as f64 / 1000.0)))
        .body(ROOT)
}

// ws_echo upgrades the connection and echoes every message back.
async fn ws_echo(req: HttpRequest, body: web::Payload) -> Result<HttpResponse, actix_web::Error> {
    let (response, mut session, mut msg_stream) = actix_ws::handle(&req, body)?;
    actix_web::rt::spawn(async move {
        while let Some(Ok(msg)) = msg_stream.next().await {
            match msg {
                Message::Text(text) => {
                    if session.text(text).await.is_err() {
                        return;
                    }
                }
                Message::Binary(bytes) => {
                    if session.binary(bytes).await.is_err() {
                        return;
                    }
                }
                Message::Ping(bytes) => {
                    if session.pong(&bytes).await.is_err() {
                        return;
                    }
                }
                Message::Pong(_) => {}
                Message::Close(_) => break,
                _ => break,
            }
        }
        let _ = session.close(None).await;
    });
    Ok(response)
}

// arg_value reads one "--name value" pair, with a fallback.
fn arg_value(name: &str, fallback: u16) -> u16 {
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        if arg == name {
            return args.next().and_then(|v| v.parse().ok()).unwrap_or(fallback);
        }
    }
    fallback
}

#[actix_web::main]
async fn main() -> std::io::Result<()> {
    let port = arg_value("--port", 8080);
    let loops = arg_value("--loops", 1) as usize;
    let mut file_body = Vec::with_capacity(FILE_BYTES);
    for i in 0..FILE_BYTES {
        file_body.push(b'a' + (i % 26) as u8);
    }
    let file_data = web::Data::new(web::Bytes::from(file_body));
    HttpServer::new(move || {
        App::new()
            .app_data(file_data.clone())
            .route("/", web::get().to(root))
            .route("/static", web::get().to(root))
            .route("/user/{id}", web::get().to(user))
            .route("/json", web::post().to(json_echo))
            .route("/file", web::get().to(file))
            .route("/mw", web::get().to(mw))
            .route("/ws", web::get().to(ws_echo))
    })
    .workers(if loops == 0 { std::thread::available_parallelism()?.get() } else { loops })
    .bind(("127.0.0.1", port))?
    .run()
    .await
}
