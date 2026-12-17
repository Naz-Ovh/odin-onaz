package onaz_tls

import "core:crypto/aead"
import "core:crypto/ed25519"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:testing"

ed_cert_hex :: "3082011b3081cea003020102021468bb04cd87fa6eb0642a95614935b0016f29109c300506032b657030143112301006035504030c096c6f63616c686f7374301e170d3236313231363139323233325a170d3336313231333139323233325a30143112301006035504030c096c6f63616c686f7374302a300506032b6570032100c118e408787677feb775481b6271e2e5d6b1d58d5b0f6ad5bb052ed04e888482a3323030301d0603551d0e04160414221816aef98e2b1988573b3caa3bf2a71a5dccdd300f0603551d130101ff040530030101ff300506032b657003410096d5def12a1dfceacb4775d21033909b72e1a464ff11df043cbd3ffa6e7375c30a60f54533f9a87c993d4b917ca8bb9d14834dee62141761a03ee6ca4810c80f"
ed_seed_hex :: "e3a1fdf3135a3f9200462f425cdf477597c716458e495dcbf69390b5617ac097"

rfc_server_hs_rec := "17030302a2d1ff334a56f5bff6594a07cc87b580233f500f45e489e7f33af35edf7869fcf40aa40aa2b8ea73f848a7ca0761" +
	"2ef9f945cb960b4068905123ea78b111b429ba9191cd05d2a389280f526134aadc7fc78c4b729df828b5ecf7b13bd9aefb0e" +
	"57f271585b8ea9bb355c7c79020716cfb9b1183ef3ab20e37d57a6b9d7477609aee6e122a4cf51427325250c7d0e50928944" +
	"4c9b3a648f1d71035d2ed65b0e3cdd0cbae8bf2d0b227812cbb360987255cc744110c453baa4fcd610928d809810e4b7ed1a" +
	"8fd991f06aa6248204797e36a6a73b70a2559c09ead686945ba246ab66e5edd8044b4c6de3fcf2a89441ac66272fd8fb330e" +
	"f8190579b3684596c960bd596eea520a56a8d650f563aad27409960dca63d3e688611ea5e22f4415cf9538d51a200c270342" +
	"72968a264ed6540c84838d89f72c24461aad6d26f59ecaba9acbbb317b66d902f4f292a36ac1b639c637ce343117b6596222" +
	"45317b49eeda0c6258f100d7d961ffb138647e92ea330faeea6dfa31c7a84dc3bd7e1b7a6c7178af36879018e3f252107f24" +
	"3d243dc7339d5684c8b0378bf30244da8c87c843f5e56eb4c5e8280a2b48052cf93b16499a66db7cca71e4599426f7d461e6" +
	"6f99882bd89fc50800becca62d6c74116dbd2972fda1fa80f85df881edbe5a37668936b335583b599186dc5c6918a396fa48" +
	"a181d6b6fa4f9d62d513afbb992f2b992f67f8afe67f76913fa388cb5630c8ca01e0c65d11c66a1e2ac4c85977b7c7a6999b" +
	"bf10dc35ae69f5515614636c0b9b68c19ed2e31c0b3b66763038ebba42f3b38edc0399f3a9f23faa63978c317fc9fa66a73f" +
	"60f0504de93b5b845e275592c12335ee340bbc4fddd502784016e4b3be7ef04dda49f4b440a30cb5d2af939828fd4ae3794e" +
	"44f94df5a631ede42c1719bfdabf0253fe5175be898e750edc53370d2b"
rfc_client_fin_rec := "170303003575ec4dc238cce60b298044a71e219c56cc77b0517fe9b93c7a4bfc44d87f38f80338ac98fc46deb384bd1caeac" +
	"ab6867d726c40546"
rfc_client_app_rec := "1703030043a23f7054b62c94d0affafe8228ba55cbefacea42f914aa66bcab3f2b9819a8a5b46b395bd54a9a20441e2b6297" +
	"4e1f5a6292a2977014bd1e3deae63aeebb21694915e4"
rfc_server_app_rec := "17030300432e937e11ef4ac740e538ad36005fc4a46932fc3225d05f82aa1b36e30efaf97d90e6dffc602dcb501a59a8fcc4" +
	"9c4bf2e5f0a21c0047c2abf332540dd032e167c2955d"
rfc_client_alert_rec := "1703030013c9872760655666b74d7ff1153efd6db6d0b0e3"
rfc_server_alert_rec := "1703030013b58fd67166ebf599d24720cfbe7efa7a8864a9"
rfc_client_fin_msg := "14000020a8ec436d677634ae525ac1fcebe11a039ec17694fac6e98527b642f2edd5ce61"

Test_Server :: struct {
	rec:               Client,
	tr:                hash.Context,
	hash_algo:         hash.Algorithm,
	aead_algo:         aead.Algorithm,
	hash_len:          int,
	key_len:           int,
	handshake_secret:  [48]u8,
	master_secret:     [48]u8,
	client_hs_secret:  [48]u8,
	server_hs_secret:  [48]u8,
	client_app_secret: [48]u8,
	server_app_secret: [48]u8,
	exporter_master:   [48]u8,
	ed_priv:           ed25519.Private_Key,
	cert:              []u8,
}

decode_hex :: proc(t: ^testing.T, s: string) -> []u8 {
	b, err := hex.decode(transmute([]u8)s, context.allocator)
	if !testing.expect(t, err == nil, "bad hex literal") {
		return nil
	}
	return b
}

expect_hex :: proc(t: ^testing.T, got: []u8, want: string, msg: string) {
	w, err := hex.decode(transmute([]u8)want, context.allocator)
	defer delete(w)
	ok := err == nil && len(got) == len(w)
	if ok {
		for i in 0 ..< len(got) {
			if got[i] != w[i] {
				ok = false
				break
			}
		}
	}
	testing.expect(t, ok, msg)
}

@(test)
test_rfc8448_key_schedule :: proc(t: ^testing.T) {
	early: [48]u8 = {}
	testing.expect_value(t, key_schedule_extract_early(.SHA256, early[:32]), Error.None)
	expect_hex(t, early[:32], "33ad0a1c607ec03b09e6cd9893680ce210adf300aa1f2660e1b22e10f170f92a", "early secret")

	ecdh_secret := decode_hex(t, "8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d")
	defer delete(ecdh_secret)
	hs_secret: [48]u8 = {}
	testing.expect_value(t, key_schedule_advance(.SHA256, early[:32], ecdh_secret, hs_secret[:32]), Error.None)
	expect_hex(t, hs_secret[:32], "1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac", "handshake secret")

	tr := decode_hex(t, "860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8")
	defer delete(tr)
	c_hs: [48]u8 = {}
	s_hs: [48]u8 = {}
	testing.expect_value(t, key_schedule_traffic_secret(.SHA256, hs_secret[:32], "c hs traffic", tr, c_hs[:32]), Error.None)
	testing.expect_value(t, key_schedule_traffic_secret(.SHA256, hs_secret[:32], "s hs traffic", tr, s_hs[:32]), Error.None)
	expect_hex(t, c_hs[:32], "b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21", "c hs traffic")
	expect_hex(t, s_hs[:32], "b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38", "s hs traffic")

	key: [32]u8 = {}
	iv: [12]u8 = {}
	testing.expect_value(t, key_schedule_derive_keys(.SHA256, .AES_GCM_128, c_hs[:32], key[:16], iv[:]), Error.None)
	expect_hex(t, key[:16], "dbfaa693d1762c5b666af5d950258d01", "client hs key")
	expect_hex(t, iv[:], "5bd3c71b836e0b76bb73265f", "client hs iv")
	testing.expect_value(t, key_schedule_derive_keys(.SHA256, .AES_GCM_128, s_hs[:32], key[:16], iv[:]), Error.None)
	expect_hex(t, key[:16], "3fce516009c21727d0f2e4e86ee403bc", "server hs key")
	expect_hex(t, iv[:], "5d313eb2671276ee13000b30", "server hs iv")

	zeros: [48]u8 = {}
	master: [48]u8 = {}
	testing.expect_value(t, key_schedule_advance(.SHA256, hs_secret[:32], zeros[:32], master[:32]), Error.None)
	expect_hex(t, master[:32], "18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919", "master secret")

	tr_app := decode_hex(t, "9608102a0f1ccc6db6250b7b7e417b1a000eaada3daae4777a7686c9ff83df13")
	defer delete(tr_app)
	c_ap: [48]u8 = {}
	s_ap: [48]u8 = {}
	exp_m: [48]u8 = {}
	testing.expect_value(t, key_schedule_traffic_secret(.SHA256, master[:32], "c ap traffic", tr_app, c_ap[:32]), Error.None)
	testing.expect_value(t, key_schedule_traffic_secret(.SHA256, master[:32], "s ap traffic", tr_app, s_ap[:32]), Error.None)
	testing.expect_value(t, key_schedule_traffic_secret(.SHA256, master[:32], "exp master", tr_app, exp_m[:32]), Error.None)
	expect_hex(t, c_ap[:32], "9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5", "c ap traffic")
	expect_hex(t, s_ap[:32], "a11af9f05531f856ad47116b45a950328204b4f44bfb6b3a4b4f1f3fcb631643", "s ap traffic")
	expect_hex(t, exp_m[:32], "fe22f881176eda18eb8f44529e6792c50c9a3f89452f68d8ae311b4309d3cf50", "exp master")
	testing.expect_value(t, key_schedule_derive_keys(.SHA256, .AES_GCM_128, c_ap[:32], key[:16], iv[:]), Error.None)
	expect_hex(t, key[:16], "17422dda596ed5d9acd890e3c63f5051", "client ap key")
	expect_hex(t, iv[:], "5b78923dee08579033e523d9", "client ap iv")
	testing.expect_value(t, key_schedule_derive_keys(.SHA256, .AES_GCM_128, s_ap[:32], key[:16], iv[:]), Error.None)
	expect_hex(t, key[:16], "9f02283b6c9c07efc26bb9f2ac92e356", "server ap key")
	expect_hex(t, iv[:], "cf782b88dd83549aadf1e984", "server ap iv")
}

@(test)
test_rfc8448_records :: proc(t: ^testing.T) {
	c: Client = {}
	c.hash_algo = .SHA256
	c.aead_algo = .AES_GCM_128
	c.hash_len = 32
	c.key_len = 16
	c.rx_keys_valid = true
	key := decode_hex(t, "dbfaa693d1762c5b666af5d950258d01")
	defer delete(key)
	iv := decode_hex(t, "5bd3c71b836e0b76bb73265f")
	defer delete(iv)
	aead.init(&c.rx_aead, .AES_GCM_128, key)
	copy(c.rx_iv[:], iv)
	c.rx_seq = 0
	rec := decode_hex(t, rfc_client_fin_rec)
	defer delete(rec)
	inner, data, err := record_decrypt_record(&c, rec)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, inner, content_handshake)
	expect_hex(t, data, rfc_client_fin_msg, "client Finished record")

	srv_key := decode_hex(t, "3fce516009c21727d0f2e4e86ee403bc")
	defer delete(srv_key)
	srv_iv := decode_hex(t, "5d313eb2671276ee13000b30")
	defer delete(srv_iv)
	aead.reset(&c.rx_aead)
	aead.init(&c.rx_aead, .AES_GCM_128, srv_key)
	copy(c.rx_iv[:], srv_iv)
	c.rx_seq = 0
	hs_rec := decode_hex(t, rfc_server_hs_rec)
	defer delete(hs_rec)
	inner, data, err = record_decrypt_record(&c, hs_rec)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, inner, content_handshake)
	testing.expect_value(t, len(data), 657)
	testing.expect(t, data[0] == hs_encrypted_extensions, "server flight EE")
	testing.expect(t, data[40] == hs_certificate, "server flight Certificate")

	corrupt := decode_hex(t, rfc_client_app_rec)
	defer delete(corrupt)
	corrupt[len(corrupt) - 1] ~= 0xff
	app_key := decode_hex(t, "17422dda596ed5d9acd890e3c63f5051")
	defer delete(app_key)
	app_iv := decode_hex(t, "5b78923dee08579033e523d9")
	defer delete(app_iv)
	aead.reset(&c.rx_aead)
	aead.init(&c.rx_aead, .AES_GCM_128, app_key)
	copy(c.rx_iv[:], app_iv)
	c.rx_seq = 0
	inner, data, err = record_decrypt_record(&c, corrupt)
	testing.expect_value(t, err, Error.Bad_MAC)

	payload: [50]u8 = {}
	for i in 0 ..< 50 {
		payload[i] = u8(i)
	}
	c.tx_keys_valid = true
	aead.init(&c.tx_aead, .AES_GCM_128, app_key)
	copy(c.tx_iv[:], app_iv)
	c.tx_seq = 0
	out_buf: [128]u8 = {}
	n, werr := record_encrypt_inner(&c, out_buf[:], content_application_data, payload[:])
	testing.expect_value(t, werr, Error.None)
	expect_hex(t, out_buf[:n], rfc_client_app_rec, "client app encryption")
	client_rec := decode_hex(t, rfc_client_app_rec)
	defer delete(client_rec)
	inner, data, err = record_decrypt_record(&c, client_rec)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, inner, content_application_data)
	expect_hex(t, data, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f3031", "client app plaintext")

	srv_app_key := decode_hex(t, "9f02283b6c9c07efc26bb9f2ac92e356")
	defer delete(srv_app_key)
	srv_app_iv := decode_hex(t, "cf782b88dd83549aadf1e984")
	defer delete(srv_app_iv)
	aead.reset(&c.rx_aead)
	aead.init(&c.rx_aead, .AES_GCM_128, srv_app_key)
	copy(c.rx_iv[:], srv_app_iv)
	c.rx_seq = 1
	srv_rec := decode_hex(t, rfc_server_app_rec)
	defer delete(srv_rec)
	inner, data, err = record_decrypt_record(&c, srv_rec)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, inner, content_application_data)
	testing.expect_value(t, len(data), 50)
	aead.reset(&c.tx_aead)
	aead.init(&c.tx_aead, .AES_GCM_128, srv_app_key)
	copy(c.tx_iv[:], srv_app_iv)
	c.tx_seq = 1
	n, werr = record_encrypt_inner(&c, out_buf[:], content_application_data, payload[:])
	testing.expect_value(t, werr, Error.None)
	expect_hex(t, out_buf[:n], rfc_server_app_rec, "server app encryption")

	c.tx_seq = 2
	n, werr = record_send_alert(&c, out_buf[:], 1, 0)
	testing.expect_value(t, werr, Error.None)
	expect_hex(t, out_buf[:n], rfc_server_alert_rec, "server alert record")
	aead.reset(&c.tx_aead)
	aead.init(&c.tx_aead, .AES_GCM_128, app_key)
	copy(c.tx_iv[:], app_iv)
	c.tx_seq = 1
	n, werr = record_send_alert(&c, out_buf[:], 1, 0)
	testing.expect_value(t, werr, Error.None)
	expect_hex(t, out_buf[:n], rfc_client_alert_rec, "client alert record")
}

seal_test_record :: proc(
	algo: aead.Algorithm,
	key: []u8,
	iv: []u8,
	seq: u64,
	inner: []u8,
	out: []u8,
) -> int {
	n := RECORD_HEADER_LEN + len(inner) + AEAD_TAG_LEN
	record_plain_header(out, content_application_data, TLS12_VERSION, len(inner) + AEAD_TAG_LEN)
	nonce: [AEAD_IV_LEN]u8 = ---
	copy(nonce[:], iv)
	for i in 0 ..< 8 {
		nonce[4 + i] ~= u8(seq >> uint((7 - i) * 8))
	}
	ct := out[RECORD_HEADER_LEN:RECORD_HEADER_LEN + len(inner)]
	tag := out[RECORD_HEADER_LEN + len(inner):n]
	aead.seal_oneshot(algo, ct, tag, key, nonce[:], out[:RECORD_HEADER_LEN], inner)
	return n
}

@(test)
test_padding_overflow_and_fuzz :: proc(t: ^testing.T) {
	key: [16]u8 = {}
	iv: [12]u8 = {}
	for i in 0 ..< 16 {
		key[i] = 0x11
	}
	for i in 0 ..< 12 {
		iv[i] = 0x22
	}
	c: Client = {}
	c.hash_algo = .SHA256
	c.aead_algo = .AES_GCM_128
	c.hash_len = 32
	c.key_len = 16
	c.rx_keys_valid = true
	aead.init(&c.rx_aead, .AES_GCM_128, key[:])
	c.rx_iv = iv
	c.rx_seq = 0
	rec: [64]u8 = {}
	zero_inner: [2]u8 = {0, 0}
	n := seal_test_record(.AES_GCM_128, key[:], iv[:], 0, zero_inner[:], rec[:])
	_, _, err := record_decrypt_record(&c, rec[:n])
	testing.expect_value(t, err, Error.Bad_Record)
	c.rx_seq = 0
	padded_inner: [5]u8 = {0x41, content_application_data, 0, 0, 0}
	n = seal_test_record(.AES_GCM_128, key[:], iv[:], 0, padded_inner[:], rec[:])
	typ, data, derr := record_decrypt_record(&c, rec[:n])
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, typ, content_application_data)
	testing.expect(t, len(data) == 1 && data[0] == 0x41, "padding strip")

	c.state = .Connected
	c.tx_keys_valid = true
	aead.init(&c.tx_aead, .AES_GCM_128, key[:])
	c.tx_iv = iv
	c.tx_seq = max(u64)
	small: [8]u8 = {}
	_, cerr := client_encrypt(&c, small[:], data)
	testing.expect_value(t, cerr, Error.Output_Too_Small)
	c.tx_seq = max(u64)
	_, cerr = client_encrypt(&c, rec[:], data)
	testing.expect_value(t, cerr, Error.Record_Overflow)

	c2: Client = {}
	cfg := Client_Config{server_name = "localhost", insecure_skip_verify = true}
	testing.expect_value(t, client_init(&c2, cfg), Error.None)
	hello: [1024]u8 = {}
	wn, herr := client_start_handshake(&c2, hello[:])
	testing.expect_value(t, herr, Error.None)
	testing.expect(t, wn > 0 && client_state(&c2) == .Wait_Server_Hello, "client hello started")
	overflow_hdr: [5]u8 = {content_handshake, 0x03, 0x03, 0x40, 0x01}
	send_buf: [512]u8 = {}
	_, _, _, ferr := client_feed(&c2, overflow_hdr[:], send_buf[:])
	testing.expect_value(t, ferr, Error.Record_Overflow)
	testing.expect_value(t, client_state(&c2), State.Failed)

	c3: Client = {}
	testing.expect_value(t, client_init(&c3, cfg), Error.None)
	wn, herr = client_start_handshake(&c3, hello[:])
	testing.expect_value(t, herr, Error.None)
	consumed3, _, _, nerr := client_feed(&c3, overflow_hdr[:4], send_buf[:])
	testing.expect_value(t, nerr, Error.Need_More_Data)
	testing.expect_value(t, consumed3, 0)

	c4: Client = {}
	testing.expect_value(t, client_init(&c4, cfg), Error.None)
	wn, herr = client_start_handshake(&c4, hello[:])
	testing.expect_value(t, herr, Error.None)
	ccs: [6]u8 = {content_change_cipher_spec, 0x03, 0x03, 0x00, 0x01, 0x01}
	consumed, send_written, ev, ierr := client_feed(&c4, ccs[:], send_buf[:])
	testing.expect_value(t, ierr, Error.Need_More_Data)
	testing.expect_value(t, consumed, 6)
	testing.expect_value(t, send_written, 0)
	testing.expect_value(t, ev.kind, Event_Kind.None)

	state: u64 = 0x9e3779b97f4a7c15
	next_byte :: proc(s: ^u64) -> u8 {
		s^ ~= s^ << 13
		s^ ~= s^ >> 7
		s^ ~= s^ << 17
		return u8(s^)
	}
	fuzz_buf: [256]u8 = {}
	for iter in 0 ..< 300 {
		// Reuse one initialized client where possible; vary header and body bytes.
		cx: Client = {}
		_ = client_init(&cx, cfg)
		hbuf: [1024]u8 = {}
		_, _ = client_start_handshake(&cx, hbuf[:])
		flen := (iter % 200) + 1
		for i in 0 ..< flen {
			fuzz_buf[i] = next_byte(&state)
		}
		if iter % 3 == 0 {
			fuzz_buf[0] = content_handshake
		} else if iter % 3 == 1 {
			fuzz_buf[0] = content_application_data
		}
		_, _, _, _ = client_feed(&cx, fuzz_buf[:flen], send_buf[:])

		cy: Client = {}
		_ = client_init(&cy, cfg)
		cy.state = .Connected
		cy.rx_keys_valid = true
		cy.hash_algo = .SHA256
		cy.aead_algo = .AES_GCM_128
		cy.hash_len = 32
		cy.key_len = 16
		aead.init(&cy.rx_aead, .AES_GCM_128, key[:])
		cy.rx_iv = iv
		for i in 0 ..< flen {
			fuzz_buf[i] = next_byte(&state)
		}
		if flen >= 5 {
			rec_len := (iter % 120) + 17
			if flen > 5 + rec_len {
				flen = 5 + rec_len
			}
			fuzz_buf[0] = content_application_data
			fuzz_buf[1] = 0x03
			fuzz_buf[2] = 0x03
			if flen >= 5 {
				put_u16(fuzz_buf[3:5], u16(flen - 5))
			}
		}
		_, _, _, _ = client_feed(&cy, fuzz_buf[:flen], send_buf[:])
	}
}

@(private)
find_fuzz_corpus_dir :: proc() -> (string, bool) {
	for cand in ([3]string{"lib/crypto/tls/testdata/fuzz", "crypto/tls/testdata/fuzz", "testdata/fuzz"}) {
		fi, err := os.stat(cand, context.allocator)
		if err == nil {
			ok := fi.type == .Directory
			os.file_info_delete(fi, context.allocator)
			if ok {
				return cand, true
			}
		}
	}
	return "", false
}

@(private)
fuzz_replay_plain :: proc(data: []u8) {
	cfg := Client_Config{server_name = "localhost", insecure_skip_verify = true}
	send_buf: [1024]u8 = {}
	c: Client
	if client_init(&c, cfg) != .None {
		return
	}
	hello: [1024]u8 = {}
	if _, err := client_start_handshake(&c, hello[:]); err != .None {
		return
	}
	c.session_id = {}
	_, _, _, _ = client_feed(&c, data, send_buf[:])

	c2: Client
	if client_init(&c2, cfg) != .None {
		return
	}
	if _, err := client_start_handshake(&c2, hello[:]); err != .None {
		return
	}
	c2.session_id = {}
	wire: [1100]u8 = {}
	wn, werr := record_write_plain(wire[:], content_handshake, TLS12_VERSION, data)
	if werr == .None {
		_, _, _, _ = client_feed(&c2, wire[:wn], send_buf[:])
	}
}

@(private)
fuzz_replay_encrypted :: proc(data: []u8) {
	cfg := Client_Config{server_name = "localhost", insecure_skip_verify = true}
	key: [16]u8 = {0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x11}
	iv: [12]u8 = {0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22}
	send_buf: [1024]u8 = {}
	for connected in ([2]bool{false, true}) {
		c: Client
		if client_init(&c, cfg) != .None {
			continue
		}
		hello: [1024]u8 = {}
		if _, err := client_start_handshake(&c, hello[:]); err != .None {
			continue
		}
		c.state = connected ? .Connected : .Wait_Encrypted_Extensions
		c.hash_algo = .SHA256
		c.aead_algo = .AES_GCM_128
		c.hash_len = 32
		c.key_len = 16
		c.rx_keys_valid = true
		aead.init(&c.rx_aead, .AES_GCM_128, key[:])
		c.rx_iv = iv
		c.rx_seq = 0
		_, _, _, _ = client_feed(&c, data, send_buf[:])
		copy_buf: [1024]u8 = {}
		if len(data) <= len(copy_buf) {
			copy(copy_buf[:len(data)], data)
			_, _, _ = record_decrypt_record(&c, copy_buf[:len(data)])
		}
	}
}

@(test)
test_fuzz_corpus_regression :: proc(t: ^testing.T) {
	dir, found := find_fuzz_corpus_dir()
	if !found {
		testing.expect(t, false, "fuzz corpus directory not found")
		return
	}
	infos, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil {
		testing.expectf(t, false, "read fuzz dir: %v", derr)
		return
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	seen := 0
	total := 0
	for fi in infos {
		if fi.type != .Regular {
			continue
		}
		path := fmt.aprintf("%s/%s", dir, fi.name)
		data, rerr := os.read_entire_file(path, context.allocator)
		delete(path)
		if rerr != nil {
			testing.expectf(t, false, "read seed %s: %v", fi.name, rerr)
			continue
		}
		seen += 1
		total += len(data)
		fuzz_replay_plain(data)
		fuzz_replay_encrypted(data)
		delete(data)
	}
	testing.expectf(t, seen >= 20 && seen <= 25, "unexpected fuzz corpus count %d", seen)
	testing.expectf(t, total < 32 * 1024, "fuzz corpus too large: %d bytes", total)
}

