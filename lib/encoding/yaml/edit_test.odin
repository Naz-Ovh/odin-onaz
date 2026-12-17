// Tests for format-preserving edit_scalar.
package yaml

import "core:strings"
import "core:testing"

@(test)
test_edit_scalar_basic_and_layout :: proc(t: ^testing.T) {
	src := "# top comment\r\nserver:\r\n  host: localhost\r\n  port: 80  # inline\r\n  name: \"old\"\r\n  single: 'keep'\r\n  note:\r\n"
	out, err := edit_scalar(src, "server.port", "443")
	defer delete(out)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, out, "# top comment\r\nserver:\r\n  host: localhost\r\n  port: 443  # inline\r\n  name: \"old\"\r\n  single: 'keep'\r\n  note:\r\n")

	out2, err2 := edit_scalar(out, "server.name", "\"new-name\"")
	defer delete(out2)
	testing.expect_value(t, err2.code, Error_Code.None)
	testing.expect(t, strings.contains(out2, "name: \"new-name\"\r\n"))
	testing.expect(t, strings.contains(out2, "single: 'keep'\r\n"))

	out3, err3 := edit_scalar(out2, "server.single", "'changed'")
	defer delete(out3)
	testing.expect_value(t, err3.code, Error_Code.None)
	testing.expect(t, strings.contains(out3, "single: 'changed'\r\n"))
	testing.expect(t, strings.contains(out3, "# top comment\r\n"))

	out4, err4 := edit_scalar(out3, "server.note", "hello")
	defer delete(out4)
	testing.expect_value(t, err4.code, Error_Code.None)
	testing.expect(t, strings.contains(out4, "note: hello\r\n"))
}

@(test)
test_edit_scalar_sequences_and_flow :: proc(t: ^testing.T) {
	src := "servers:\n  - host: a\n    port: 1\n  - host: b\n    port: 2\n"
	out, err := edit_scalar(src, "servers.1.port", "8080")
	defer delete(out)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, out, "servers:\n  - host: a\n    port: 1\n  - host: b\n    port: 8080\n")

	seq_src := "l:\n  - a\n  - b\n"
	seq_out, seq_err := edit_scalar(seq_src, "l.1", "z")
	defer delete(seq_out)
	testing.expect_value(t, seq_err.code, Error_Code.None)
	testing.expect_value(t, seq_out, "l:\n  - a\n  - z\n")

	flow_src := "{a: 1, b: 2}\n"
	flow_out, flow_err := edit_scalar(flow_src, "a", "9")
	defer delete(flow_out)
	testing.expect_value(t, flow_err.code, Error_Code.None)
	testing.expect_value(t, flow_out, "{a: 9, b: 2}\n")

	flow2, flow2_err := edit_scalar(flow_src, "b", "\"two\"")
	defer delete(flow2)
	testing.expect_value(t, flow2_err.code, Error_Code.None)
	testing.expect_value(t, flow2, "{a: 1, b: \"two\"}\n")

	nested := "root: {servers: [10,20, {port: 1}]}\n"
	nout, nerr := edit_scalar(nested, "root.servers.2.port", "443")
	defer delete(nout)
	testing.expect_value(t, nerr.code, Error_Code.None)
	testing.expect_value(t, nout, "root: {servers: [10,20, {port: 443}]}\n")
}

@(test)
test_edit_scalar_blocks_and_multiline :: proc(t: ^testing.T) {
	src := "a: |\n  line1\n  line2\nb: 2\n"
	out, err := edit_scalar(src, "a", "plain")
	defer delete(out)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, out, "a: plain\nb: 2\n")

	folded := "a: >-\n  hello\n  world\nb: 2\n"
	fout, ferr := edit_scalar(folded, "a", "\"folded\"")
	defer delete(fout)
	testing.expect_value(t, ferr.code, Error_Code.None)
	testing.expect_value(t, fout, "a: \"folded\"\nb: 2\n")

	plain_multi := "a: hello\n   world\nb: 2\n"
	pout, perr := edit_scalar(plain_multi, "a", "bye")
	defer delete(pout)
	testing.expect_value(t, perr.code, Error_Code.None)
	testing.expect_value(t, pout, "a: bye\nb: 2\n")

	quoted_multi := "a: \"hello\n  world\"\nb: 2\n"
	qout, qerr := edit_scalar(quoted_multi, "a", "x")
	defer delete(qout)
	testing.expect_value(t, qerr.code, Error_Code.None)
	testing.expect_value(t, qout, "a: x\nb: 2\n")

	last_src := "a: hello\nb: |\n  last"
	lout, lerr := edit_scalar(last_src, "b", "end")
	defer delete(lout)
	testing.expect_value(t, lerr.code, Error_Code.None)
	testing.expect_value(t, lout, "a: hello\nb: end")
}

@(test)
test_edit_scalar_no_trailing_newline_and_anchors :: proc(t: ^testing.T) {
	src := "a: 1\nb: 22"
	out, err := edit_scalar(src, "b", "333")
	defer delete(out)
	testing.expect_value(t, err.code, Error_Code.None)
	testing.expect_value(t, out, "a: 1\nb: 333")

	anc := "a: &x 1\nb: *x\n"
	aout, aerr := edit_scalar(anc, "a", "2")
	defer delete(aout)
	testing.expect_value(t, aerr.code, Error_Code.None)
	testing.expect_value(t, aout, "a: &x 2\nb: *x\n")

	quoted_key := "'a.b': 1\nc: 2\n"
	qkout, qkerr := edit_scalar(quoted_key, "'a.b'", "3")
	defer delete(qkout)
	testing.expect_value(t, qkerr.code, Error_Code.None)
	testing.expect_value(t, qkout, "'a.b': 3\nc: 2\n")

	multidoc := "a: 1\n---\na: 2\n"
	mout, merr := edit_scalar(multidoc, "a", "9")
	defer delete(mout)
	testing.expect_value(t, merr.code, Error_Code.None)
	testing.expect_value(t, mout, "a: 9\n---\na: 2\n")
}

@(test)
test_edit_scalar_errors_and_rejections :: proc(t: ^testing.T) {
	_, miss := edit_scalar("a: 1\n", "b.c", "2")
	testing.expect_value(t, miss.code, Error_Code.Syntax)
	testing.expect(t, len(miss.msg) > 0, "missing path has message")

	_, oor := edit_scalar("a:\n  - 1\n  - 2\n", "a.5", "3")
	testing.expect_value(t, oor.code, Error_Code.Syntax)
	testing.expect(t, len(oor.msg) > 0, "out of range has message")

	_, dup := edit_scalar("a: 1\na: 2\n", "a", "3")
	testing.expect_value(t, dup.code, Error_Code.Dup_Key)

	_, parse_bad := edit_scalar("a: [1,\n", "a", "2")
	testing.expect_value(t, parse_bad.code, Error_Code.Syntax)

	_, inj1 := edit_scalar("a: 1\n", "a", "x\ny: 2")
	testing.expect(t, inj1.code != Error_Code.None, "rejects newline key injection")
	_, inj2 := edit_scalar("{a: 1, b: 2}\n", "a", "1, c: 3")
	testing.expect(t, inj2.code != Error_Code.None, "rejects flow key injection")
	_, unclosed := edit_scalar("a: 1\n", "a", "[1,")
	testing.expect(t, unclosed.code != Error_Code.None, "rejects unclosed flow")
	_, block_rep := edit_scalar("a: 1\n", "a", "|-\n  x")
	testing.expect(t, block_rep.code != Error_Code.None, "rejects block replacement")

	for bad_rep in ([?]string{"# x", "", "   ", "\n"}) {
		_, rep_err := edit_scalar("a: 1\n", "a", bad_rep)
		testing.expectf(t, rep_err.code != Error_Code.None, "rejects node-less replacement %q", bad_rep)
		testing.expectf(t, len(rep_err.msg) > 0, "node-less replacement %q has message", bad_rep)
	}
	for null_rep in ([?]string{"~", "null"}) {
		null_out, null_err := edit_scalar("a: 1\n", "a", null_rep)
		defer delete(null_out)
		testing.expectf(t, null_err.code == Error_Code.None, "allows explicit null replacement %q", null_rep)
		expect_out := "a: ~\n" if null_rep == "~" else "a: null\n"
		testing.expectf(t, null_out == expect_out, "explicit null replacement %q output", null_rep)
	}

	_, coll := edit_scalar("a: [1, 2]\n", "a", "3")
	testing.expect(t, coll.code != Error_Code.None, "rejects collection target")

	_, dup_keypath := edit_scalar("- a\n- b\n", "2", "c")
	testing.expect(t, dup_keypath.code != Error_Code.None, "rejects out of range index")

	flow_ok, flow_ok_err := edit_scalar("a: 1\n", "a", "[2, 3]")
	defer delete(flow_ok)
	testing.expect_value(t, flow_ok_err.code, Error_Code.None)
	testing.expect_value(t, flow_ok, "a: [2, 3]\n")

	flow_map_ok, flow_map_err := edit_scalar("a: 1\n", "a", "{x: 2}")
	defer delete(flow_map_ok)
	testing.expect_value(t, flow_map_err.code, Error_Code.None)
	testing.expect_value(t, flow_map_ok, "a: {x: 2}\n")
}

@(test)
test_edit_scalar_more_contexts :: proc(t: ^testing.T) {
	block_seq := "l:\n  - |\n    first\n    second\n  - tail\n"
	bs_out, bs_err := edit_scalar(block_seq, "l.0", "new")
	defer delete(bs_out)
	testing.expect_value(t, bs_err.code, Error_Code.None)
	testing.expect_value(t, bs_out, "l:\n  - new\n  - tail\n")

	flow_seq := "[1, 2, 3]\n"
	fs_out, fs_err := edit_scalar(flow_seq, "1", "9")
	defer delete(fs_out)
	testing.expect_value(t, fs_err.code, Error_Code.None)
	testing.expect_value(t, fs_out, "[1, 9, 3]\n")

	flow_empty := "{a: , b: 2}\n"
	fe_out, fe_err := edit_scalar(flow_empty, "a", "x")
	defer delete(fe_out)
	testing.expect_value(t, fe_err.code, Error_Code.None)
	testing.expect_value(t, fe_out, "{a: x , b: 2}\n")

	bom := "\xEF\xBB\xBFa: 1\nb: 2\n"
	bom_out, bom_err := edit_scalar(bom, "a", "7")
	defer delete(bom_out)
	testing.expect_value(t, bom_err.code, Error_Code.None)
	testing.expect_value(t, bom_out, "\xEF\xBB\xBFa: 7\nb: 2\n")

	crlf_block := "a: |\r\n  old\r\nb: 2\r\n"
	cb_out, cb_err := edit_scalar(crlf_block, "a", "new")
	defer delete(cb_out)
	testing.expect_value(t, cb_err.code, Error_Code.None)
	testing.expect_value(t, cb_out, "a: new\r\nb: 2\r\n")

	flow_comment := "{a: 1, # keep\n b: 2}\n"
	fc_out, fc_err := edit_scalar(flow_comment, "b", "3")
	defer delete(fc_out)
	testing.expect_value(t, fc_err.code, Error_Code.None)
	testing.expect_value(t, fc_out, "{a: 1, # keep\n b: 3}\n")

	seq_plain_multi := "l:\n  - hello\n    world\n  - z\n"
	sm_out, sm_err := edit_scalar(seq_plain_multi, "l.0", "bye")
	defer delete(sm_out)
	testing.expect_value(t, sm_err.code, Error_Code.None)
	testing.expect_value(t, sm_out, "l:\n  - bye\n  - z\n")

	tag_src := "a: !!str 123\n"
	tag_out, tag_err := edit_scalar(tag_src, "a", "456")
	defer delete(tag_out)
	testing.expect_value(t, tag_err.code, Error_Code.None)
	testing.expect_value(t, tag_out, "a: !!str 456\n")

	quoted_colon_key := "\"a:b\": 1\n"
	qc_out, qc_err := edit_scalar(quoted_colon_key, "a:b", "2")
	defer delete(qc_out)
	testing.expect_value(t, qc_err.code, Error_Code.None)
	testing.expect_value(t, qc_out, "\"a:b\": 2\n")
}
