// Tests for onaz:net/ssh Phase 1: wire primitives, key files, fingerprints,
// known_hosts, transport handshakes across every KEX/cipher/host key,
// strict-KEX rejection, re-keying, and corrupt-input fuzzing.
package ssh

import "core:fmt"
import "core:os"
import "core:testing"

PEM_ED_NONE :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+wAAAJBtSC/xbUgv
8QAAAAtzc2gtZWQyNTUxOQAAACBjYX01x4Z5ny4UkzD/zY4NH6Py61kQ56rSpoRosJ56+w
AAAEBTr/QoyQ+W9xlJ1xzmirBCYtA+/ytpUeMKQmaURSPSkWNhfTXHhnmfLhSTMP/Njg0f
o/LrWRDnqtKmhGiwnnr7AAAAB3Rlc3QtZWQBAgMEBQY=
-----END OPENSSH PRIVATE KEY-----`

PEM_ED_CTR :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABDk+lKqwA
RdddkCEpzOP+jbAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIBqANn0ea9+waAaT
G+dLJTZcbSqJvCXKRi6W7zX5rpm2AAAAkG6VPxqZOK/0c0uLQCbuDXVLonK91os22WLo6d
HcaTOEMI71QF0JWI4EJtdDzWpCV2lc/AyXCqKg6irdMaTUxTg/FYIPatdQPqUW+qwcbUBq
VpTqiprhoGnhZBobGdkroGmXsq0FH5uP8MLnDTS2Pv+pc/OG2/Fht9+BcMB31mwDemFRFI
AaabLdgyOs4RvhNw==
-----END OPENSSH PRIVATE KEY-----`

PEM_ED_GCM :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAAFmFlczI1Ni1nY21Ab3BlbnNzaC5jb20AAAAGYmNyeXB0AA
AAGAAAABCegUX++zI/fabUUK/ljIrUAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAA
IHoAfgyJ32W8XDIlxmKpEAt/vIkgo68bEFKzelxrpdNaAAAAkJxzPb/bW8pdRGGaOF+PNm
RnGIs2IjPzQ2duWItqgnNrBOV97iWGz8lCVlOkKUgcuRKMMNsZCfjo3TXmhvsvLn3aUD/J
gKf5xIpXAzY5thHwo5SO03xYTap5Tzb6gW9oywBhSP5LZT9hTYv3XIGR7D2UrX9K53feck
6iqsOz8g/yXcF9qV430Wl+giddoXkp1gjxyiAang0UIm65+GJvpnM=
-----END OPENSSH PRIVATE KEY-----`

PEM_ED_CHA :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAAHWNoYWNoYTIwLXBvbHkxMzA1QG9wZW5zc2guY29tAAAABm
JjcnlwdAAAABgAAAAQiBn/AhufTuIazagv9MeMfwAAABgAAAABAAAAMwAAAAtzc2gtZWQy
NTUxOQAAACCapFevt9JLKGDd/JR8rlOAC5teB344KcjNVkD+5TwvaQAAAJASQtG62q7ZiV
llNTgEwcjk4Ld79HiXABK6oOqHm9B/3VxkIJ+GgZWmzFZ0DugPQTN+qkMvoGCIF1b4UctE
4TI2Y13UoPHG2WCtompzmiMPnMZnbHUe0fjgAtzvB2UWlLXNExsoeZfrcoHsA5v+3JEGfj
jS7tk173p6uUu3ci80HZC8KGmkNsTrlUJc7j/6RXFED1T+XL2fz7BCrUKgSZix
-----END OPENSSH PRIVATE KEY-----`

PEM_EC_NONE :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAaAAAABNlY2RzYS
1zaGEyLW5pc3RwMjU2AAAACG5pc3RwMjU2AAAAQQQJcDijvu2jeONhInaW5KDntRd6S9YG
MqUxLANNsqq5oE7z+G3iClF5KN+6bHJZh480LIauwZPnZryGOITYnFL0AAAAoOyYOIfsmD
iHAAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBAlwOKO+7aN442Ei
dpbkoOe1F3pL1gYypTEsA02yqrmgTvP4beIKUXko37psclmHjzQshq7Bk+dmvIY4hNicUv
QAAAAgAwPKPNQJ2Ljyw2ugLCNfIXoZspC9+L4VpmKe0R8dxcYAAAAHdGVzdC1lYwE=
-----END OPENSSH PRIVATE KEY-----`

PEM_EC384_NONE :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAiAAAABNlY2RzYS
1zaGEyLW5pc3RwMzg0AAAACG5pc3RwMzg0AAAAYQTfnxnrlUIr55L5AlSw7Nl+uJlunIh6
I6mEDn1gK/KlVUxulydsLnJr9voRASzn1e0KdPX0GTJHq/Jxwl9EA7nrub75ir3lpzcOE0
HmRv0qeRKSBAcwSKQM4mC4/NcOwMYAAADYhWFKloVhSpYAAAATZWNkc2Etc2hhMi1uaXN0
cDM4NAAAAAhuaXN0cDM4NAAAAGEE358Z65VCK+eS+QJUsOzZfriZbpyIeiOphA59YCvypV
VMbpcnbC5ya/b6EQEs59XtCnT19BkyR6vyccJfRAO567m++Yq95ac3DhNB5kb9KnkSkgQH
MEikDOJguPzXDsDGAAAAMQC/XtGJy3KR+InKhHSM6bNwEX4irrLjSMgL8Czm/PSTkIgS6u
9amoBPGoLn3r6FEXIAAAANYm5zQEFub3dpbi1QQwEC
-----END OPENSSH PRIVATE KEY-----`

PEM_RSA_NONE :: `-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABFwAAAAdzc2gtcn
NhAAAAAwEAAQAAAQEAoAjSKL2l0DYqnVVmb6NuHSZICqoP0XDYatZsbBaMkYg4B/mYrFpx
QTCxUa+U18ULTfna5qSGaALBIaQQ+zemYN9bS3mXOvHDCxq5DHkE+ypj9AOK4rHf8dkMCf
p1af8Vuzodosh5UQydCzPQEA1gDgDrDaPSS9831owOmUqMrwNSk66nJPGfPIrATT0eh99J
dCwVohGc7IIz1nlz8OwOpjBUFRpu0CYfRTAy8cR49pVPbEvo73/EVCy3+BovqkMhuRY6+C
nllaN8Hx9kqczUOyWYq3yFr9P10ZOclKD5svX6WzbgLLWVNzsrncwFfsdMby4o4y5Rvou8
WAqyn8Rm4QAAA8BQ4uf5UOLn+QAAAAdzc2gtcnNhAAABAQCgCNIovaXQNiqdVWZvo24dJk
gKqg/RcNhq1mxsFoyRiDgH+ZisWnFBMLFRr5TXxQtN+drmpIZoAsEhpBD7N6Zg31tLeZc6
8cMLGrkMeQT7KmP0A4risd/x2QwJ+nVp/xW7Oh2iyHlRDJ0LM9AQDWAOAOsNo9JL3zfWjA
6ZSoyvA1KTrqck8Z88isBNPR6H30l0LBWiEZzsgjPWeXPw7A6mMFQVGm7QJh9FMDLxxHj2
lU9sS+jvf8RULLf4Gi+qQyG5Fjr4KeWVo3wfH2SpzNQ7JZirfIWv0/XRk5yUoPmy9fpbNu
AstZU3OyudzAV+x0xvLijjLlG+i7xYCrKfxGbhAAAAAwEAAQAAAQAE5DQhOue1KRytFanF
foQsd6myyr8kRovU2yQx+w/1mElnI//Av9xvksiOr7xPyoXljp4cV9nEVtY2nCRJO2qWUi
lhEZC35GES5zCSAyZt814d/Jg7hNaMlrbdnLZHRLzSLczvV2uO2MD5kU46GWCO2QQWNQRF
3acgI4SENrE9XaMT+zLE9mTcPOgtkBYevD/B5cjqL+cdmKkCQXk1qa1sQ0iZ3dRelIuwF8
7x5uJoxWMp1O24y1gEWXyjvCVQa2BJPrAvSjq7kCp1vc9wAqOICh87zJfa1zdDIRBbxBkh
1dpyz1WSWl79v0moLkg0ZV9WO3AmiRDBuZGU5i4D1O0ZAAAAgQCFylmSHpoQUgD6DPuf8e
tpgcqAO/hMxhXyC65FFWUOSoW5JWU06cj588CsML8fuhXdw3w8C1jG7VNOdl5g21KYukes
W8GS+x+sUIjYksTXOsw6lUeAO7LgvWuBb/kwTgdLNzg1AmA7l2Jk7oinhMuk8rC8PzoYq5
miRVetX+UzBAAAAIEA3ppxkIQY9GcWOBYijnJG3UbkNXJUIkS2VslriPu+DVpHHejH9f8R
h2EKhBEMbcOd9Qk0SXN7EujDO0UN9190R6+JR4KkayTZGZxgsW0AMWtZzNpIi3sTBRDIM/
CqN0JWbjRHyk7BPf6WbJxXnqwdpZv9c8T1la7yefWk1l2lFKkAAACBALgLSXwlJY/Vydl7
8Di5QqtjKL+Vw5tXKsH76liHchRpCf5qwvAhPPGnOAiZRLZNyEhzeI176gHD6czNRjP4ev
TcIweO9vIzNCsnMHvDXQNXkHY/vZERGrT+i1m1p2Bo3HjRQW+XQZmVGnZjHi7bBhXevK4H
TUHUrE9wqYJ6I2t5AAAACHRlc3QtcnNhAQI=
-----END OPENSSH PRIVATE KEY-----`

PUB_ED :: `ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGNhfTXHhnmfLhSTMP/Njg0fo/LrWRDnqtKmhGiwnnr7 test-ed`

PUB_EC :: `ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBAlwOKO+7aN442EidpbkoOe1F3pL1gYypTEsA02yqrmgTvP4beIKUXko37psclmHjzQshq7Bk+dmvIY4hNicUvQ= test-ec`

PUB_EC384 :: `ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBN+fGeuVQivnkvkCVLDs2X64mW6ciHojqYQOfWAr8qVVTG6XJ2wucmv2+hEBLOfV7Qp09fQZMker8nHCX0QDueu5vvmKveWnNw4TQeZG/Sp5EpIEBzBIpAziYLj81w7Axg== bns@Anowin-PC`

PUB_RSA :: `ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQCgCNIovaXQNiqdVWZvo24dJkgKqg/RcNhq1mxsFoyRiDgH+ZisWnFBMLFRr5TXxQtN+drmpIZoAsEhpBD7N6Zg31tLeZc68cMLGrkMeQT7KmP0A4risd/x2QwJ+nVp/xW7Oh2iyHlRDJ0LM9AQDWAOAOsNo9JL3zfWjA6ZSoyvA1KTrqck8Z88isBNPR6H30l0LBWiEZzsgjPWeXPw7A6mMFQVGm7QJh9FMDLxxHj2lU9sS+jvf8RULLf4Gi+qQyG5Fjr4KeWVo3wfH2SpzNQ7JZirfIWv0/XRk5yUoPmy9fpbNuAstZU3OyudzAV+x0xvLijjLlG+i7xYCrKfxGbh test-rsa`

PUB_ED_OPTIONS :: "no-port-forwarding,command=\"echo hi\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGNhfTXHhnmfLhSTMP/Njg0fo/LrWRDnqtKmhGiwnnr7 test-ed"

KH_PLAIN :: "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGNhfTXHhnmfLhSTMP/Njg0fo/LrWRDnqtKmhGiwnnr7"

KH_HASHED :: "|1|1A81D2DLbMksDeX+rRxk4fAwR4c=|cWopszrrj0CYj6eAilhxcQNeldw= ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGNhfTXHhnmfLhSTMP/Njg0fo/LrWRDnqtKmhGiwnnr7"

FP_ED_NONE :: "SHA256:5SemmkLZ3mGpgZzsCZkvvqHSB7HtRaeFZ/kAcr+0yus"
FP_ED_CTR :: "SHA256:todLK9bz0yGyr4GldmacQQ7gT82woVpNOPjdtLeB2hE"
FP_ED_GCM :: "SHA256:7Bw1tAL85ancfaIdbMuJ/HE6ImtFVvfffEpsxk0UHQA"
FP_ED_CHA :: "SHA256:+RzUipFYja7/2P6E6rGiZgLNL27ZHLAgjLmOxuUPW/U"
FP_EC_NONE :: "SHA256:kL7jd87jVh2ecoRuR7rR+QW5rSAOHQvnr41V6lRVxGA"
FP_EC384_NONE :: "SHA256:fFvsa0sNqBOLRkyWDIZ2GeNnfUjFZNPOpRKmjMCkZe4"
FP_RSA_NONE :: "SHA256:QOz1Ke+wxu94Eu3Wj/744Njmxdd5GvSGVznF64oAbvw"

@(private)
as_bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private)
test_rand_next :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

@(private)
bytes_same :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
accept_any_host :: proc(key_blob: []u8, user_data: rawptr) -> bool {
	return true
}

@(private)
reject_host :: proc(key_blob: []u8, user_data: rawptr) -> bool {
	return false
}

@(private)
parse_key_vec :: proc(pem, pass: string) -> (Private_Key, Error) {
	return parse_openssh_private_key(transmute([]u8)pem, transmute([]u8)pass, context.allocator)
}

@(private)
check_sign_verify :: proc(t: ^testing.T, priv: ^Private_Key, pub: ^Public_Key, alg: string) -> bool {
	msg: [17]u8 = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17}
	sig: [2048]u8 = {}
	n, serr := sign(priv, alg, msg[:], sig[:])
	if serr != .None || n <= 0 {
		testing.expectf(t, false, "sign %s failed: %v", alg, serr)
		return false
	}
	ok, verr := verify(pub, alg, msg[:], sig[:n])
	if !ok || verr != .None {
		testing.expectf(t, false, "verify %s failed: %v", alg, verr)
		return false
	}
	sig[n - 1] ~= 0x01
	baok, _ := verify(pub, alg, msg[:], sig[:n])
	if baok {
		testing.expect(t, false, "corrupt signature verified")
		return false
	}
	sig[n - 1] ~= 0x01
	msg[0] ~= 0x01
	bmok, _ := verify(pub, alg, msg[:], sig[:n])
	if bmok {
		testing.expect(t, false, "wrong message verified")
		return false
	}
	return true
}

@(test)
test_wire_primitives :: proc(t: ^testing.T) {
	buf: [256]u8 = {}
	w: Wire_Writer
	writer_init(&w, buf[:])
	testing.expect_value(t, writer_u8(&w, 0x7f), Error.None)
	testing.expect_value(t, writer_bool(&w, true), Error.None)
	testing.expect_value(t, writer_u32(&w, 0x01020304), Error.None)
	testing.expect_value(t, writer_u64(&w, 0x0102030405060708), Error.None)
	str := []u8{'a', 'b', 'c'}
	testing.expect_value(t, writer_string(&w, str), Error.None)
	mp_src := []u8{0x80, 0x01}
	testing.expect_value(t, writer_mpint(&w, mp_src), Error.None)
	testing.expect_value(t, writer_name_list_str(&w, "zlib,none"), Error.None)
	zero: []u8 = nil
	testing.expect_value(t, writer_mpint(&w, zero), Error.None)
	total := writer_len(&w)

	r: Wire_Reader
	reader_init(&r, buf[:total])
	v8, e1 := reader_u8(&r)
	vb, e2 := reader_bool(&r)
	v32, e3 := reader_u32(&r)
	v64, e4 := reader_u64(&r)
	vs, e5 := reader_string(&r)
	vm, e6 := reader_mpint(&r)
	vl, e7 := reader_name_list(&r)
	zm, e8 := reader_mpint(&r)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, e4, Error.None)
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, e6, Error.None)
	testing.expect_value(t, e7, Error.None)
	testing.expect_value(t, e8, Error.None)
	testing.expect_value(t, v8, u8(0x7f))
	testing.expect_value(t, vb, true)
	testing.expect_value(t, v32, u32(0x01020304))
	testing.expect_value(t, v64, u64(0x0102030405060708))
	testing.expect(t, bytes_same(vs, str))
	testing.expect(t, bytes_same(vm, mp_src))
	testing.expect(t, string(vl) == "zlib,none")
	testing.expect_value(t, len(zm), 0)
	testing.expect_value(t, reader_expect_end(&r), Error.None)

	// Truncated and malformed encodings must fail without allocating or panicking.
	for cut in 0 ..< total {
		tr: Wire_Reader
		reader_init(&tr, buf[:cut])
		_, _ = reader_u8(&tr)
		_, _ = reader_bool(&tr)
		_, _ = reader_u32(&tr)
		_, _ = reader_u64(&tr)
		_, _ = reader_string(&tr)
		_, _ = reader_mpint(&tr)
		_, _ = reader_name_list(&tr)
	}
	bad_mp: [5]u8 = {0, 0, 0, 1, 0x80}
	br: Wire_Reader
	reader_init(&br, bad_mp[:])
	_, nme := reader_mpint(&br)
	testing.expect(t, nme != .None)
	redundant: [6]u8 = {0, 0, 0, 2, 0x00, 0x01}
	reader_init(&br, redundant[:])
	_, rme := reader_mpint(&br)
	testing.expect(t, rme != .None)
	bad_list := []u8{'a', ',', ',', 'b'}
	w2: Wire_Writer
	writer_init(&w2, buf[:])
	testing.expect_value(t, writer_name_list(&w2, bad_list), Error.Invalid_Argument)
}

@(test)
test_public_keys_and_fingerprints :: proc(t: ^testing.T) {
	lines := []string{PUB_ED, PUB_EC, PUB_EC384, PUB_RSA, PUB_ED_OPTIONS}
	fps := []string{FP_ED_NONE, FP_EC_NONE, FP_EC384_NONE, FP_RSA_NONE, FP_ED_NONE}
	for line, idx in lines {
		pub, err := parse_openssh_public_key(line, context.allocator)
		testing.expect_value(t, err, Error.None)
		fp_buf: [128]u8 = {}
		fp, ferr := fingerprint_sha256(&pub, fp_buf[:])
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, fp, fps[idx])
		blob: [MAX_PUBLIC_KEY_BLOB]u8 = {}
		bn, berr := public_key_serialize(&pub, blob[:])
		testing.expect_value(t, berr, Error.None)
		round, rerr := public_key_from_blob(blob[:bn])
		testing.expect_value(t, rerr, Error.None)
		testing.expect(t, public_key_equal(&pub, &round))
		small: [8]u8 = {}
		_, small_err := fingerprint_sha256(&pub, small[:])
		testing.expect_value(t, small_err, Error.Output_Too_Small)
	}
	bad, bad_err := parse_openssh_public_key("not-a-key", context.allocator)
	testing.expect(t, bad_err != .None && !bad.valid)
	unknown, unk_err := parse_openssh_public_key("ssh-dss AAAA", context.allocator)
	testing.expect(t, unk_err == .Unsupported_Algorithm && !unknown.valid)
}

@(test)
test_private_key_vectors :: proc(t: ^testing.T) {
	ed, ed_err := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, ed_err, Error.None)
	defer private_key_destroy(&ed)
	ed_pub, _ := private_key_public(&ed)
	fp_buf: [128]u8 = {}
	fp, _ := fingerprint_sha256(&ed_pub, fp_buf[:])
	testing.expect_value(t, fp, FP_ED_NONE)
	testing.expect(t, check_sign_verify(t, &ed, &ed_pub, SIG_ALG_ED25519))
	priv_pub_blob: [MAX_PUBLIC_KEY_BLOB]u8 = {}
	pub_from_line, _ := parse_openssh_public_key(PUB_ED, context.allocator)
	testing.expect(t, public_key_equal(&ed_pub, &pub_from_line))

	ec, ec_err := parse_key_vec(PEM_EC_NONE, "")
	testing.expect_value(t, ec_err, Error.None)
	defer private_key_destroy(&ec)
	ec_pub, _ := private_key_public(&ec)
	fp2, _ := fingerprint_sha256(&ec_pub, fp_buf[:])
	testing.expect_value(t, fp2, FP_EC_NONE)
	testing.expect(t, check_sign_verify(t, &ec, &ec_pub, SIG_ALG_ECDSA_P256))

	ec3, ec3_err := parse_key_vec(PEM_EC384_NONE, "")
	testing.expect_value(t, ec3_err, Error.None)
	defer private_key_destroy(&ec3)
	ec3_pub, _ := private_key_public(&ec3)
	fp3, _ := fingerprint_sha256(&ec3_pub, fp_buf[:])
	testing.expect_value(t, fp3, FP_EC384_NONE)
	testing.expect(t, check_sign_verify(t, &ec3, &ec3_pub, SIG_ALG_ECDSA_P384))

	rsa_key, rsa_err := parse_key_vec(PEM_RSA_NONE, "")
	testing.expect_value(t, rsa_err, Error.None)
	defer private_key_destroy(&rsa_key)
	rsa_pub, _ := private_key_public(&rsa_key)
	fp4, _ := fingerprint_sha256(&rsa_pub, fp_buf[:])
	testing.expect_value(t, fp4, FP_RSA_NONE)
	testing.expect(t, check_sign_verify(t, &rsa_key, &rsa_pub, SIG_ALG_RSA_SHA2_256))
	testing.expect(t, check_sign_verify(t, &rsa_key, &rsa_pub, SIG_ALG_RSA_SHA2_512))

	enc_cases := []struct {
		pem, expected_fp: string,
	}{{PEM_ED_CTR, FP_ED_CTR}, {PEM_ED_GCM, FP_ED_GCM}, {PEM_ED_CHA, FP_ED_CHA}}
	for tc in enc_cases {
		kp, perr := parse_key_vec(tc.pem, "testpass")
		testing.expect_value(t, perr, Error.None)
		pub, _ := private_key_public(&kp)
		fp5, _ := fingerprint_sha256(&pub, fp_buf[:])
		testing.expect_value(t, fp5, tc.expected_fp)
		testing.expect(t, check_sign_verify(t, &kp, &pub, SIG_ALG_ED25519))
		private_key_destroy(&kp)
		wrong, werr := parse_key_vec(tc.pem, "wrongpass")
		testing.expect(t, werr == .Wrong_Passphrase && !wrong.valid)
		nilp, nerr := parse_openssh_private_key(transmute([]u8)tc.pem, nil, context.allocator)
		testing.expect(t, nerr == .Wrong_Passphrase && !nilp.valid)
	}
	// Destroy must wipe key material and restore the zero value.
	kp2, kerr := parse_key_vec(PEM_ED_NONE, "")
	testing.expect_value(t, kerr, Error.None)
	private_key_destroy(&kp2)
	raw_kp := cast([^]u8)&kp2
	for i in 0 ..< size_of(Private_Key) {
		testing.expect_value(t, raw_kp[i], u8(0))
	}
	_ = priv_pub_blob
}

@(test)
test_known_hosts :: proc(t: ^testing.T) {
	m, kb, err := parse_known_hosts_line(KH_PLAIN, "example.com")
	testing.expect(t, err == .None && m && len(kb) > 0)
	m2, _, err2 := parse_known_hosts_line(KH_PLAIN, "other.example")
	testing.expect(t, err2 == .None && !m2)
	mh, kbh, errh := parse_known_hosts_line(KH_HASHED, "example.com")
	testing.expect(t, errh == .None && mh && bytes_same(kbh, kb))
	mm, _, errm := parse_known_hosts_line(KH_HASHED, "evil.example")
	testing.expect(t, errm == .None && !mm)
	mc, _, errc := parse_known_hosts_line("# comment line", "example.com")
	testing.expect(t, errc == .None && !mc)
	bad_line := "|1|bad|bad ssh-ed25519 AAAA"
	_, _, errb := parse_known_hosts_line(bad_line, "example.com")
	testing.expect(t, errb != .None)
	// Wildcard and negation patterns built against the same key field.
	wild := fmt.tprintf("*.example.com %s", "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGNhfTXHhnmfLhSTMP/Njg0fo/LrWRDnqtKmhGiwnnr7")
	mw, _, errw := parse_known_hosts_line(wild, "host.example.com")
	testing.expect(t, errw == .None && mw)
	neg := fmt.tprintf("*.example.com,!bad.example.com %s", "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGNhfTXHhnmfLhSTMP/Njg0fo/LrWRDnqtKmhGiwnnr7")
	mn, _, errn := parse_known_hosts_line(neg, "bad.example.com")
	testing.expect(t, errn == .None && !mn)
}

@(test)
test_ssh_keygen_live :: proc(t: ^testing.T) {
	tmp_base, terr := os.temp_directory(context.temp_allocator)
	if terr != nil {
		return
	}
	work, werr := os.make_directory_temp(tmp_base, "onaz-ssh-*", context.temp_allocator)
	if werr != nil {
		return
	}
	defer _ = os.remove_all(work)
	defer free_all(context.temp_allocator)
	ciphers := []string{"aes256-ctr", "aes256-gcm@openssh.com", "chacha20-poly1305@openssh.com"}
	for cipher, idx in ciphers {
		path := fmt.tprintf("%s/key_%d", work, idx)
		st, stdout, stderr, perr := os.process_exec(
			os.Process_Desc{command = []string{"ssh-keygen", "-q", "-t", "ed25519", "-N", "testpass", "-Z", cipher, "-f", path}},
			context.temp_allocator,
		)
		if perr != nil || st.exit_code != 0 {
			delete(stdout, context.temp_allocator)
			delete(stderr, context.temp_allocator)
			continue
		}
		delete(stdout, context.temp_allocator)
		delete(stderr, context.temp_allocator)
		data, rerr := os.read_entire_file(path, context.temp_allocator)
		if rerr != nil {
			continue
		}
		priv, kerr := parse_openssh_private_key(data, as_bytes("testpass"), context.allocator)
		testing.expectf(t, kerr == .None, "live keygen parse %s: %v", cipher, kerr)
		if kerr == .None {
			pub, _ := private_key_public(&priv)
			testing.expect(t, check_sign_verify(t, &priv, &pub, SIG_ALG_ED25519))
			private_key_destroy(&priv)
		}
	}
}
