package secure_headers

import "onaz:ono/request"

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: request.Skip

// Header_Setting is one security header value in Config. nil sends the default value, false
// leaves the header out, true sends the default (an error where there is none), a string sends that text.
Header_Setting :: union {
	bool,
	string,
}

// Permission is one feature of Permissions-Policy.
Permission :: struct {
	name:  string, // Feature name, such as "camera". A bad form is an app_error.
	allow: []string, // "self", "*" or an origin such as "https://app.example". Empty means none.
}

// Reporting_Endpoint is one named URL of Reporting-Endpoints.
Reporting_Endpoint :: struct {
	name: string, // Endpoint name in the report_to group.
	url:  string, // Endpoint URL.
}

// Config configures the security headers middleware. The zero value sends the modern defaults
// (COOP, CORP, Origin-Agent-Cluster, Referrer-Policy, HSTS and the X- headers). A header the
// handler sets itself wins over the default. Wrong settings become an app_error at start.
Config :: struct {
	content_security_policy:             Csp,             // not sent when empty
	content_security_policy_report_only: Csp,             // not sent when empty
	permissions_policy:                  []Permission,    // not sent when empty
	cross_origin_embedder_policy:        Header_Setting,  // default: not sent
	cross_origin_opener_policy:          Header_Setting,  // same-origin
	cross_origin_resource_policy:        Header_Setting,  // same-origin
	origin_agent_cluster:                Header_Setting,  // ?1
	referrer_policy:                     Header_Setting,  // no-referrer
	reporting_endpoints:                 []Reporting_Endpoint,
	strict_transport_security:           Header_Setting,  // max-age=15552000; includeSubDomains
	x_content_type_options:              Header_Setting,  // nosniff
	x_dns_prefetch_control:              Header_Setting,  // off
	x_download_options:                  Header_Setting,  // noopen
	x_frame_options:                     Header_Setting,  // SAMEORIGIN
	x_permitted_cross_domain_policies:   Header_Setting,  // none
	x_xss_protection:                    Header_Setting,  // 0
	skip:                                Skip,
}

// Csp holds the sources of one Content-Security-Policy. Each []string field is that directive's
// source list, sent space-joined. Empty lists are left out. CSP_NONCE in a list becomes a fresh
// per-request nonce. A source with a line break, ";" or ",", or a bare keyword, is an app_error.
Csp :: struct {
	default_src:               []string, // default-src sources. Empty leaves the directive out.
	script_src:                []string, // script-src sources.
	script_src_attr:           []string, // script-src-attr sources.
	script_src_elem:           []string, // script-src-elem sources.
	style_src:                 []string, // style-src sources.
	style_src_attr:            []string, // style-src-attr sources.
	style_src_elem:            []string, // style-src-elem sources.
	img_src:                   []string, // img-src sources.
	font_src:                  []string, // font-src sources.
	connect_src:               []string, // connect-src sources.
	media_src:                 []string, // media-src sources.
	object_src:                []string, // object-src sources.
	frame_src:                 []string, // frame-src sources.
	child_src:                 []string, // child-src sources.
	manifest_src:              []string, // manifest-src sources.
	worker_src:                []string, // worker-src sources.
	base_uri:                  []string, // base-uri sources.
	form_action:               []string, // form-action sources.
	frame_ancestors:           []string, // frame-ancestors sources.
	navigate_to:               []string, // navigate-to sources.
	sandbox:                   []string, // sandbox tokens.
	require_trusted_types_for: []string, // require-trusted-types-for tokens.
	trusted_types:             []string, // trusted-types sources.
	report_uri:                string, // report-uri value. Empty leaves it out.
	report_to:                 string, // report-to group name. Empty leaves it out.
	upgrade_insecure_requests: bool, // Sends upgrade-insecure-requests when true.
	block_all_mixed_content:   bool, // Sends block-all-mixed-content when true.
}
