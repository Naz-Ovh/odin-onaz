// Public types, errors and owned value destructors for onaz:sdk/s3.
package s3

import "base:runtime"
import "onaz:net/http"

Error :: enum u8 {
	None,
	Invalid_Argument,
	Buffer_Too_Small,
	Http_Error,
	Bad_Status,
	S3_Error,
	Invalid_Xml,
	Out_Of_Memory,
}

// Credentials are the AWS/S3-compatible access key pair and optional STS token.
Credentials :: struct {
	access_key:    string,
	secret_key:    string,
	session_token: string,
}

// Config selects an S3-compatible endpoint, bucket and signing identity.
Config :: struct {
	endpoint:         string,
	region:           string,
	bucket:           string,
	credentials:      Credentials,
	force_path_style: bool,
	http_options:     http.Options,
}

// S3_Error_Info is the parsed XML Error response returned on S3_Error.
S3_Error_Info :: struct {
	code:       string,
	message:    string,
	request_id: string,
	status:     u16,
	allocator:  runtime.Allocator,
}

// Object_Meta is the HEAD metadata for one object; release with object_meta_destroy.
Object_Meta :: struct {
	content_length: u64,
	etag:           string,
	content_type:   string,
	last_modified:  string,
	allocator:      runtime.Allocator,
}

// Object_Summary is one entry from ListObjectsV2; strings are owned by List_Result.
Object_Summary :: struct {
	key:           string,
	etag:          string,
	last_modified: string,
	size:          u64,
}

// List_Params filters and pages ListObjectsV2.
List_Params :: struct {
	prefix:             string,
	delimiter:          string,
	continuation_token: string,
	start_after:        string,
	max_keys:           int,
}

// List_Result is one ListObjectsV2 page; release with list_result_destroy.
List_Result :: struct {
	objects:                 []Object_Summary,
	common_prefixes:         []string,
	is_truncated:            bool,
	next_continuation_token: string,
	allocator:               runtime.Allocator,
}

// Completed_Part names one uploaded multipart part and its returned ETag.
Completed_Part :: struct {
	part_number: int,
	etag:        string,
}

// Raw_Response is the status, copied headers and owned body from request_raw.
Raw_Response :: struct {
	status:          u16,
	headers:         []http.Header,
	body:            []u8,
	allocator:       runtime.Allocator,
	header_storage:  []u8,
}

@(require_results)
clone_owned_string :: proc (text: string, allocator: runtime.Allocator) -> (out: string, err: Error) {
	if len(text) == 0 {
		return "", .None
	}
	cloned, cerr := make([]u8, len(text), allocator)
	if cerr != nil {
		return "", .Out_Of_Memory
	}
	copy(cloned, text)
	return string(cloned), .None
}

free_owned_string :: proc (text: string, allocator: runtime.Allocator) {
	if len(text) > 0 && raw_data(text) != nil {
		runtime.delete(text, allocator)
	}
}

s3_error_destroy :: proc (info: ^S3_Error_Info) {
	if info == nil {
		return
	}
	allocator := info.allocator
	free_owned_string(info.code, allocator)
	free_owned_string(info.message, allocator)
	free_owned_string(info.request_id, allocator)
	info^ = S3_Error_Info{allocator = allocator}
}

object_meta_destroy :: proc (meta: ^Object_Meta) {
	if meta == nil {
		return
	}
	allocator := meta.allocator
	free_owned_string(meta.etag, allocator)
	free_owned_string(meta.content_type, allocator)
	free_owned_string(meta.last_modified, allocator)
	meta^ = Object_Meta{allocator = allocator}
}

list_result_destroy :: proc (result: ^List_Result) {
	if result == nil {
		return
	}
	allocator := result.allocator
	if result.objects != nil {
		for obj in result.objects {
			free_owned_string(obj.key, allocator)
			free_owned_string(obj.etag, allocator)
			free_owned_string(obj.last_modified, allocator)
		}
		runtime.delete(result.objects, allocator)
	}
	if result.common_prefixes != nil {
		for prefix in result.common_prefixes {
			free_owned_string(prefix, allocator)
		}
		runtime.delete(result.common_prefixes, allocator)
	}
	free_owned_string(result.next_continuation_token, allocator)
	result^ = List_Result{allocator = allocator}
}

raw_response_destroy :: proc (res: ^Raw_Response) {
	if res == nil {
		return
	}
	allocator := res.allocator
	if res.body != nil {
		runtime.delete(res.body, allocator)
	}
	if res.header_storage != nil {
		runtime.delete(res.header_storage, allocator)
	}
	if res.headers != nil {
		runtime.delete(res.headers, allocator)
	}
	res^ = Raw_Response{allocator = allocator}
}
