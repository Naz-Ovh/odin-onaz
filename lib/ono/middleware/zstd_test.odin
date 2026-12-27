package middleware

import "core:testing"

@(test)
test_zstd_accept_encoding_qvalues :: proc(t: ^testing.T) {
	testing.expect(t, accepts_zstd("zstd"), "plain zstd")
	testing.expect(t, accepts_zstd("gzip, zstd;q=0.5"), "q=0.5 accepted")
	testing.expect(t, accepts_zstd("zstd;q=0.8"), "q=0.8 accepted")
	testing.expect(t, !accepts_zstd("zstd;q=0"), "q=0 rejected")
	testing.expect(t, !accepts_zstd("zstd;q=0.0"), "q=0.0 rejected")
	testing.expect(t, !accepts_zstd("zstd;q=0.000"), "q=0.000 rejected")
	testing.expect(t, !accepts_zstd("gzip"), "gzip only")
}
