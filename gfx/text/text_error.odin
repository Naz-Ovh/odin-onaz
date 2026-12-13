package text

import "base:runtime"

// Text_Error is the complete failure vocabulary of this package,
// shared by every OS backend so its numbering is identical on all
// targets: engine values first (including Unsupported, returned by
// the non-Linux stub), then the portable run-construction values
// Bad_Span, Invalid_Utf8 and Buffer_Too_Small from runs.odin, then
// Bad_Advance and Bad_Options from paragraph.odin, then Bad_Range
// from hit.odin, then Bad_Style from styled.odin (all appended
// last so existing numbering is unchanged).
Text_Error :: enum u8 {
	None,
	Library_Missing,
	Symbol_Missing,
	Fontconfig_Failed,
	No_Fonts,
	Face_Failed,
	Shape_Failed,
	Unsupported,
	Bad_Span,
	Invalid_Utf8,
	Buffer_Too_Small,
	Bad_Advance,
	Bad_Options,
	Bad_Range,
	Bad_Style,
}
// Error is a text engine or allocation error.
Error :: union #shared_nil {
	Text_Error,
	runtime.Allocator_Error,
}
