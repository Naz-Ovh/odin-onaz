# onaz:sdk/s3

A pure-Odin S3-compatible object storage SDK for AWS S3, Cloudflare R2,
Backblaze B2, MinIO and DigitalOcean Spaces. It combines a zero-allocation
stack-buffer AWS SigV4 signer with a thin `onaz:net/http` client. Import it as
`import "onaz:sdk/s3"` with `-collection:onaz=<repo>/lib`.

## Quick start

```odin
import "core:os"
import "onaz:sdk/s3"

access_key := os.get_env("AWS_ACCESS_KEY_ID", context.allocator)
defer delete(access_key, context.allocator)
secret_key := os.get_env("AWS_SECRET_ACCESS_KEY", context.allocator)
defer delete(secret_key, context.allocator)
cfg := s3.Config{
	endpoint = "https://s3.us-east-1.amazonaws.com", // or R2/MinIO endpoint
	region = "us-east-1",
	bucket = "my-bucket",
	credentials = s3.Credentials{
		access_key = access_key,
		secret_key = secret_key,
	},
	// force_path_style = true for MinIO or custom endpoints.
}

if err := s3.put_object(&cfg, "hello.txt", transmute([]u8)string("hello")); err != nil {
	// handle
}

body, err := s3.get_object(&cfg, "hello.txt")
if err == nil {
	defer delete(body, context.allocator)
	// use body
}

meta, herr := s3.head_object(&cfg, "hello.txt")
if herr == nil {
	defer s3.object_meta_destroy(&meta)
	// meta.content_length, meta.etag, meta.content_type, meta.last_modified
}
```

`Config.endpoint` is parsed for scheme and authority; an endpoint with a path
other than `/` is rejected. With `force_path_style = false` (default) requests
use virtual-host style (`bucket.host/key`). With `force_path_style = true`
requests use path style (`host/bucket/key`). `Config.http_options` tunes the
underlying HTTP client; custom headers there are signed and sent.

## Client API

All fallible procs are `@(require_results)` and return `Error`. Allocating
results are owned by the caller with the supplied allocator.

- `put_object(cfg, key, data, error_info := nil, allocator := context.allocator) -> Error`
- `get_object(cfg, key, error_info := nil, allocator := context.allocator) -> (body: []u8, err: Error)`
- `head_object(cfg, key, error_info := nil, allocator := context.allocator) -> (meta: Object_Meta, err: Error)`
- `delete_object(cfg, key, error_info := nil, allocator := context.allocator) -> Error`
- `list_objects_v2(cfg, params: List_Params = {}, error_info := nil, allocator := context.allocator) -> (List_Result, Error)`
- `create_multipart_upload(cfg, key, error_info := nil, allocator := context.allocator) -> (upload_id: string, err: Error)`
- `upload_part(cfg, key, upload_id, part_number, data, error_info := nil, allocator := context.allocator) -> (etag: string, err: Error)`
- `complete_multipart_upload(cfg, key, upload_id, parts: []Completed_Part, error_info := nil, allocator := context.allocator) -> (etag: string, err: Error)`
- `abort_multipart_upload(cfg, key, upload_id, error_info := nil, allocator := context.allocator) -> Error`
- `presign_get(cfg, key, expires_seconds := 3600, now_unix := 0, allocator := context.allocator) -> (url: string, err: Error)`
- `presign_put(cfg, key, expires_seconds := 3600, now_unix := 0, allocator := context.allocator) -> (url: string, err: Error)`
- `request_raw(cfg, method, path, query := nil, headers := nil, body := nil, allocator := context.allocator) -> (Raw_Response, Error)`

`List_Params` carries `prefix`, `delimiter`, `continuation_token`, `start_after`
and `max_keys`. `List_Result` owns all strings and slices; release it with
`list_result_destroy`. `Object_Meta` and `S3_Error_Info` own their strings and
have `object_meta_destroy` / `s3_error_destroy`.

On a non-2xx response with an S3 XML error body, operations return `.S3_Error`
and, when `error_info` is non-nil, fill the supplied `S3_Error_Info` (`code`,
`message`, `request_id`, `status`, `allocator`). Without an XML body the
operation returns `.Bad_Status`. `request_raw` must be given a raw URL path
without a query and returns any HTTP status with its copied headers and body;
release it with `raw_response_destroy`.

Multipart strings (`upload_id`, part ETags and the completed ETag) are owned by
the allocator and freed with `runtime.delete(value, allocator)`. `parts` is
borrowed for the complete call.

## Zero-allocation SigV4

The signer formats canonical requests, string-to-sign and the `Authorization`
value directly into stack buffers:

```odin
key := s3.derive_signing_key(secret_key, "20130524", "us-east-1", "s3")
auth_buf: [512]u8
n, err := s3.sign_request_into(auth_buf[:], s3.Sign_Request{
	method = "GET",
	host = "examplebucket.s3.amazonaws.com",
	path = "/test.txt",
	headers = []s3.Sign_Header{
		{name = "Range", value = "bytes=0-9"},
		{name = "x-amz-content-sha256", value = s3.EMPTY_SHA256},
		{name = "x-amz-date", value = "20130524T000000Z"},
	},
	payload_hash = s3.EMPTY_SHA256,
	access_key = "AKIAIOSFODNN7EXAMPLE", // test key from the AWS SigV4 example
	region = "us-east-1",
	service = "s3",
	amz_date = "20130524T000000Z",
}, key)
```

`derive_signing_key` performs the four daily HMAC-SHA256 derivations without
allocation; cache its result per day/region/credential and pass it to repeated
`sign_request_into` calls to skip them. `presign_url` builds a full presigned
URL into caller memory from a `Presign_Request`, including
`X-Amz-Algorithm`, `X-Amz-Credential`, `X-Amz-Date`, `X-Amz-Expires`,
`X-Amz-SignedHeaders`, optional `X-Amz-Security-Token` and `X-Amz-Signature`.

The signer implements strict AWS URI encoding (unreserved `A-Z a-z 0-9 - _ . ~`,
preserving `/` in paths), sorted canonical query parameters, sorted lowercase
headers with trimmed/collapsed values, and exports `EMPTY_SHA256` and
`UNSIGNED_PAYLOAD`. `sign_request_into` and `presign_url` allocate zero bytes.

## Response parsing

`xml.odin` is a small streaming tag scanner with no DOM. It decodes ListObjectsV2
responses (`Contents`, `Key`, `Size`, `ETag`, `LastModified`, `CommonPrefixes`,
`IsTruncated`, `NextContinuationToken`) and S3 `Error` bodies, handling XML
entities and rejecting malformed or truncated documents with `.Invalid_Xml`.

## Tests

`s3_test.odin` verifies official AWS SigV4 vectors (S3 header and presigned
URL examples plus general get/post/query-sort vectors), proves
`sign_request_into` allocates zero bytes with `mem.Tracking_Allocator`, parses
XML (including entities, common prefixes and malformed input), and runs a
loopback HTTP server covering path-style and virtual-host-style CRUD, listing,
multipart upload, presigning, error XML parsing and `request_raw`.

Run the package checks from the repository root:

    odin check lib/sdk/s3 -collection:onaz=lib -no-entry-point -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors
    odin test lib/sdk/s3 -collection:onaz=lib -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
