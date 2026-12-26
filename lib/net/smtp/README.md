# onaz:net/smtp

A pure-Odin SMTP package with a mailer client, an RFC 5322 MIME builder, a
zero-copy sans-I/O protocol core and a thin `onaz:net/loop` server driver.
The core files (`types.odin`, `proto.odin`, `mime.odin`, `server_core.odin`)
import no networking or OS packages.

## Mailer client

`send_mail(cfg, msg, allocator)` opens one connection, authenticates as
configured, sends one message and quits. For a batch over one connection use
`Client`: `client_connect`, `client_send`, `client_noop`, `client_rset`,
`client_quit` and `client_close`.

```odin
import smtp "onaz:net/smtp"

msg := smtp.Message{
	from      = "sender@example.com",
	to        = []string{"to@example.com"},
	subject   = "Hello",
	text_body = "Plain body",
}
err := smtp.send_mail(smtp.Config{
	host = "smtp.example.com",
	port = 587,
	username = "user",
	password = "secret",
	helo_domain = "client.example.com",
	tls_mode = .StartTLS,
}, msg)
```

Transport modes: `Tls_Mode.StartTLS` (default port 587), `.Implicit_TLS`
(465) and `.None` (25). TLS uses `core:crypto/tls`, which offers
X25519MLKEM768 by default and uses it when the server supports it.
A zero `port` picks the default for the mode, zero
`timeout_ms` uses 30 s. The client speaks EHLO (falling back to HELO),
STARTTLS, PIPELINING, SIZE and AUTH PLAIN/LOGIN. Credentials are never sent
over plaintext unless `cfg.allow_insecure_auth` is true; otherwise connect
fails closed with `.Tls_Required`.

## MIME builder

`build_mime(msg, dst, boundary := "")` appends an RFC 5322 message to a
dynamic byte buffer: From, To, Cc, Reply-To (Bcc is envelope-only), Subject,
Date, Message-ID, custom headers, `text/plain`, `text/html`,
`multipart/alternative` and `multipart/mixed` Base64 attachments wrapped at
76 characters. Non-ASCII subjects and filenames use UTF-8 B encoded-words,
and body line endings are normalized to CRLF. CR or LF in any address,
subject, header name/value, filename, content type, inline cid or boundary is
rejected with `.Header_Injection`.

## Protocol core

- `parse_command`, `parse_reply_line` and `parse_reply` parse borrowed slices
  with no per-line allocation. CRLF scanning uses SIMD lanes when available.
- `dot_stuff` and `dot_unstuff` handle SMTP DATA transparency.
  `Dot_Unstuffer` plus `dot_unstuff_feed` stream dot-unstuffing and
  `"\r\n.\r\n"` termination across arbitrary chunk boundaries with an
  optional output cap.
- `Server_Session` is the sans-I/O SMTP server state machine:
  `server_session_init`, `server_session_feed` and
  `server_session_destroy`. It handles EHLO/HELO, AUTH PLAIN/LOGIN (including
  challenge flows), MAIL FROM with SIZE, RCPT TO with recipient limits, DATA
  with incremental dot-unstuffing and size limits, RSET, NOOP, VRFY, QUIT and
  pipelining. Callbacks are `on_auth`, `on_mail_from`, `on_rcpt_to` and
  `on_message`; all borrowed arguments are valid only during the call.
  Enabling `enable_starttls` advertises STARTTLS and sets
  `starttls_requested` after the 220 reply; the driver upgrades TLS and calls
  `server_session_starttls_complete`.

## Loop server

`server_init`, `server_listen`, `server_run`, `server_stop`,
`server_local_port` and `server_destroy` host concurrent sessions on
`onaz:net/loop` with no locks, one session per connection and bounded
command/message/output buffers. `server_start` combines init and listen;
`server_loop` exposes the loop for timers and deferred jobs. Responses are
written with `loop.write`; `.Backpressure` resumes from
`on_writable`. The loop driver has no TLS transport yet, so it shuts the
connection down after flushing the STARTTLS 220 response.

## Tests

```sh
VET="-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors"
odin test lib/net/smtp -collection:onaz=lib $VET -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

The suite covers command/multiline reply parsing, 1-byte dot-stuffing and
unstuffing splits, plain/HTML/alternative/MIME attachment output, UTF-8
subjects, header injection rejection, the sans-I/O session state machine
(auth, pipelining, limits, bad order, RSET) and a loopback mailer-to-loop
server multipart send with envelope verification and zero tracking leaks.
