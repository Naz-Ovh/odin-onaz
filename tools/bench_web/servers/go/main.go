// Go standard-library server of the cross-framework benchmark: the same
// routes and bodies as the ono, Bun and Hono servers in ../ .
// The WebSocket echo is hand-rolled on http.Hijacker because the standard
// library has no server WebSocket; everything else is plain net/http.

package main

import (
	"bufio"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"runtime"
	"strconv"
	"strings"
	"time"
)

const (
	rootBody = "Hello, World!"
	textCT   = "text/plain; charset=utf-8"
	jsonCT   = "application/json"
	fileCT   = "application/octet-stream"
	fileSize = 64 * 1024
	wsGUID   = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
)

var fileBody []byte

type userView struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

type jsonBody struct {
	Name *string `json:"name"`
	Age  *int    `json:"age"`
}

type jsonEcho struct {
	Name string `json:"name"`
	Age  int    `json:"age"`
}

// writeText sends a plain text answer with the exact content type used by
// every server in this benchmark.
func writeText(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", textCT)
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(status)
	_, _ = io.WriteString(w, body)
}

// writeJSON sends v as one JSON answer.
func writeJSON(w http.ResponseWriter, v any) {
	data, err := json.Marshal(v)
	if err != nil {
		writeText(w, http.StatusInternalServerError, "invalid json")
		return
	}
	w.Header().Set("Content-Type", jsonCT)
	w.Header().Set("Content-Length", strconv.Itoa(len(data)))
	_, _ = w.Write(data)
}

func rootHandler(w http.ResponseWriter, r *http.Request) {
	_ = r
	writeText(w, http.StatusOK, rootBody)
}

func userHandler(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, userView{ID: r.PathValue("id"), Name: "user"})
}

// jsonHandler validates {"name":string,"age":int} and answers it back.
func jsonHandler(w http.ResponseWriter, r *http.Request) {
	data, err := io.ReadAll(r.Body)
	if err != nil {
		writeText(w, http.StatusBadRequest, "invalid json")
		return
	}
	var body jsonBody
	if err := json.Unmarshal(data, &body); err != nil || body.Name == nil || body.Age == nil ||
		len(*body.Name) < 1 || len(*body.Name) > 64 || *body.Age < 0 || *body.Age > 120 {
		writeText(w, http.StatusBadRequest, "invalid json")
		return
	}
	writeJSON(w, jsonEcho{Name: *body.Name, Age: *body.Age})
}

func fileHandler(w http.ResponseWriter, r *http.Request) {
	_ = r
	w.Header().Set("Content-Type", fileCT)
	w.Header().Set("Content-Length", strconv.Itoa(len(fileBody)))
	_, _ = w.Write(fileBody)
}

// middleware is the usual net/http wrapper shape.
type middleware func(http.Handler) http.Handler

// chain applies the middlewares outside-in: chain(h, a, b) runs a first.
func chain(h http.Handler, mws ...middleware) http.Handler {
	for i := len(mws) - 1; i >= 0; i-- {
		h = mws[i](h)
	}
	return h
}

// requestID sets a fresh X-Request-Id of 32 lower-case hex digits.
func requestID(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var raw [16]byte
		if _, err := rand.Read(raw[:]); err == nil {
			w.Header().Set("X-Request-Id", hex.EncodeToString(raw[:]))
		}
		next.ServeHTTP(w, r)
	})
}

// corsAny sets Access-Control-Allow-Origin: *.
func corsAny(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		next.ServeHTTP(w, r)
	})
}

// timingWriter sets the timing headers just before the status line goes out.
type timingWriter struct {
	http.ResponseWriter
	start time.Time
	wrote bool
}

func (w *timingWriter) WriteHeader(status int) {
	if w.wrote {
		return
	}
	w.wrote = true
	micros := time.Since(w.start).Microseconds()
	w.Header().Set("X-Response-Time-Us", strconv.FormatInt(micros, 10))
	w.Header().Set("Server-Timing", fmt.Sprintf("total;dur=%.3f", float64(micros)/1000))
	w.ResponseWriter.WriteHeader(status)
}

func (w *timingWriter) Write(data []byte) (int, error) {
	if !w.wrote {
		w.WriteHeader(http.StatusOK)
	}
	return w.ResponseWriter.Write(data)
}

// timing measures the rest of the chain like the other frameworks do.
func timing(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		next.ServeHTTP(&timingWriter{ResponseWriter: w, start: time.Now()}, r)
	})
}

// headerHasToken reports whether a comma list header holds token.
func headerHasToken(value, token string) bool {
	for _, part := range strings.Split(value, ",") {
		if strings.EqualFold(strings.TrimSpace(part), token) {
			return true
		}
	}
	return false
}

// readWSFrame reads one client frame and returns its opcode and payload.
func readWSFrame(r *bufio.Reader) (byte, []byte, error) {
	var head [2]byte
	if _, err := io.ReadFull(r, head[:]); err != nil {
		return 0, nil, err
	}
	opcode := head[0] & 0x0f
	masked := head[1]&0x80 != 0
	length := uint64(head[1] & 0x7f)
	if length == 126 {
		var ext [2]byte
		if _, err := io.ReadFull(r, ext[:]); err != nil {
			return 0, nil, err
		}
		length = uint64(binary.BigEndian.Uint16(ext[:]))
	} else if length == 127 {
		var ext [8]byte
		if _, err := io.ReadFull(r, ext[:]); err != nil {
			return 0, nil, err
		}
		length = binary.BigEndian.Uint64(ext[:])
	}
	if length > 16<<20 {
		return 0, nil, fmt.Errorf("message too large")
	}
	var mask [4]byte
	if masked {
		if _, err := io.ReadFull(r, mask[:]); err != nil {
			return 0, nil, err
		}
	}
	payload := make([]byte, length)
	if _, err := io.ReadFull(r, payload); err != nil {
		return 0, nil, err
	}
	if masked {
		for i := range payload {
			payload[i] ^= mask[i%4]
		}
	}
	return opcode, payload, nil
}

// writeWSFrame sends one unmasked server frame.
func writeWSFrame(conn net.Conn, opcode byte, payload []byte) error {
	head := []byte{0x80 | opcode}
	switch {
	case len(payload) < 126:
		head = append(head, byte(len(payload)))
	case len(payload) <= 0xffff:
		head = append(head, 126, byte(len(payload)>>8), byte(len(payload)))
	default:
		head = append(head, 127)
		var ext [8]byte
		binary.BigEndian.PutUint64(ext[:], uint64(len(payload)))
		head = append(head, ext[:]...)
	}
	if _, err := conn.Write(head); err != nil {
		return err
	}
	_, err := conn.Write(payload)
	return err
}

// wsHandler upgrades the connection and echoes every message back.
func wsHandler(w http.ResponseWriter, r *http.Request) {
	key := r.Header.Get("Sec-WebSocket-Key")
	if key == "" || !headerHasToken(r.Header.Get("Upgrade"), "websocket") ||
		!headerHasToken(r.Header.Get("Connection"), "upgrade") ||
		r.Header.Get("Sec-WebSocket-Version") != "13" {
		writeText(w, http.StatusBadRequest, "bad websocket request")
		return
	}
	hijacker, ok := w.(http.Hijacker)
	if !ok {
		writeText(w, http.StatusInternalServerError, "hijack unavailable")
		return
	}
	conn, rw, err := hijacker.Hijack()
	if err != nil {
		return
	}
	defer conn.Close()
	sum := sha1.Sum([]byte(key + wsGUID))
	accept := base64.StdEncoding.EncodeToString(sum[:])
	_, _ = fmt.Fprintf(rw,
		"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n",
		accept)
	if err := rw.Flush(); err != nil {
		return
	}
	for {
		opcode, payload, err := readWSFrame(rw.Reader)
		if err != nil {
			return
		}
		switch opcode {
		case 1, 2:
			if err := writeWSFrame(conn, opcode, payload); err != nil {
				return
			}
		case 9:
			if err := writeWSFrame(conn, 10, payload); err != nil {
				return
			}
		case 8:
			_ = writeWSFrame(conn, 8, nil)
			return
		default:
			return
		}
	}
}

func main() {
	port := flag.Int("port", 8080, "port to listen on")
	loops := flag.Int("loops", 1, "worker threads (0 means all cores)")
	flag.Parse()
	if *loops > 0 {
		runtime.GOMAXPROCS(*loops)
	}
	fileBody = make([]byte, fileSize)
	for i := range fileBody {
		fileBody[i] = byte('a' + i%26)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", rootHandler)
	mux.HandleFunc("GET /static", rootHandler)
	mux.HandleFunc("GET /user/{id}", userHandler)
	mux.HandleFunc("POST /json", jsonHandler)
	mux.HandleFunc("GET /file", fileHandler)
	mux.Handle("GET /mw", chain(http.HandlerFunc(rootHandler), requestID, corsAny, timing))
	mux.HandleFunc("GET /ws", wsHandler)
	server := &http.Server{
		Addr:    fmt.Sprintf("127.0.0.1:%d", *port),
		Handler: mux,
	}
	if err := server.ListenAndServe(); err != nil {
		panic(err)
	}
}
