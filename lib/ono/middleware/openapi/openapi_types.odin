package openapi

import "onaz:valo"

// Answer_Doc describes one answer of a route. The body rules are rules only, such as `valo.str("name", ...)`.
Answer_Doc :: struct {
	status:       u16,
	description:  string, // Empty: the usual name of the status, such as "Not Found".
	content_type: string, // Empty: application/json. Used only when body has fields.
	body:         []valo.Field, // Empty: the answer has no body.
	list:         bool, // The body is an array of objects built from body.
}

// Route_Doc is the text of one route in the OpenAPI document. `describe` copies all of it.
// Fields given as params, query, headers, body and answers are rules only: no field may have a target,
// because a target points into the stack of the handler. The rules are never kept after describe returns.
Route_Doc :: struct {
	summary, description, id: string, // id becomes operationId; it must be unique.
	tags:                     []string,
	deprecated:               bool,
	hidden:                   bool, // The route stays out of the document.
	params, query, headers:   []valo.Field, // params: path parameters. A parameter of the pattern that is not here is plain text.
	body:                     []valo.Field,
	body_type:                string, // Empty: application/json.
	body_optional:            bool,
	answers:                  []Answer_Doc,
	security:                 []string, // Names from Openapi_Info.security. Any one of them is enough.
}

// Security_Kind is the way a client shows who it is.
Security_Kind :: enum u8 {
	Bearer, // Authorization: Bearer <token>
	Api_Key, // A key in a header (the default) or in the query.
	Basic, // Authorization: Basic <base64>
	Cookie, // A key in a cookie.
}

// Security_Doc is one way to log in. Routes name it in Route_Doc.security.
// The name may have letters, digits, dot, dash and underscore.
Security_Doc :: struct {
	name:          string,
	kind:          Security_Kind,
	description:   string,
	key_name:      string, // Api_Key and Cookie: the name of the header, query value or cookie. Empty: X-API-Key, or session.
	bearer_format: string, // Bearer: a hint such as "JWT".
	in_query:      bool, // Api_Key: the key is in the query, not in a header.
}

// Openapi_Info is the head of the document. `title` and `version` default to "API" and "0.0.0".
Openapi_Info :: struct {
	title, version, description: string,
	servers:                     []string,
	security:                    []Security_Doc,
	include_undescribed:         bool, // List the routes that no describe call names, with plain text parameters.
}
