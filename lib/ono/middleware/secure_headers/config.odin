package secure_headers

import "onaz:ono/request"

Skip :: request.Skip

Header_Setting :: union {
	bool,
	string,
}

Permission :: struct {
	name:  string,
	allow: []string,
}

Reporting_Endpoint :: struct {
	name: string,
	url:  string,
}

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

Csp :: struct {
	default_src:               []string,
	script_src:                []string,
	script_src_attr:           []string,
	script_src_elem:           []string,
	style_src:                 []string,
	style_src_attr:            []string,
	style_src_elem:            []string,
	img_src:                   []string,
	font_src:                  []string,
	connect_src:               []string,
	media_src:                 []string,
	object_src:                []string,
	frame_src:                 []string,
	child_src:                 []string,
	manifest_src:              []string,
	worker_src:                []string,
	base_uri:                  []string,
	form_action:               []string,
	frame_ancestors:           []string,
	navigate_to:               []string,
	sandbox:                   []string,
	require_trusted_types_for: []string,
	trusted_types:             []string,
	report_uri:                string,
	report_to:                 string,
	upgrade_insecure_requests: bool,
	block_all_mixed_content:   bool,
}
