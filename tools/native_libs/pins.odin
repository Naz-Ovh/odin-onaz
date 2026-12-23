package main

// Pin names one upstream source snapshot and the package that builds it.
// sha256 describes the UNCOMPRESSED tar, because GitHub does not promise
// stable gzip bytes. To change a version, update url, sha256 and source_dir
// together, then port the package's c/shim.c.
Pin :: struct {
	target:     string,
	url:        string,
	sha256:     string,
	source_dir: string,
	env:        [2]string,
	build_sh:   string,
	build_ps1:  string,
}

@(rodata)
PINS := [?]Pin{
	{
		target     = "js",
		url        = "https://codeload.github.com/quickjs-ng/quickjs/tar.gz/6d46d07d04041b40f4f49eaa7fdebe44c314c699",
		sha256     = "35ddbb962fe05a6b69667d154eebd1bf9c98b345fcb69506a4e04e93f2831595",
		source_dir = "lib/js/vendor/quickjs-ng-0.17.0",
		env        = {"ONAZ_QUICKJS_NG_DIR", "QUICKJS_NG_DIR"},
		build_sh   = "lib/js/build_lib.sh",
		build_ps1  = "lib/js/build_lib.ps1",
	},
	{
		target     = "secp256k1",
		url        = "https://codeload.github.com/bitcoin-core/secp256k1/tar.gz/6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d",
		sha256     = "041f08f1ac64c5822e2ce95598c3c7d5b161fc7579fb7ba0e3a8b189a9586c32",
		source_dir = "lib/crypto/secp256k1/vendor/secp256k1-0.8.0",
		env        = {"ONAZ_SECP256K1_DIR", "SECP256K1_DIR"},
		build_sh   = "lib/crypto/secp256k1/build_lib.sh",
		build_ps1  = "lib/crypto/secp256k1/build_lib.ps1",
	},
}
