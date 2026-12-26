// Runs an Odin build with -internal-cached and copies the artifact to out_path.
// Odin keeps .odin-cache next to -out, so the temporary output lives directly
// in the repository root and the finished file moves to its requested path.
"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const { spawnSync } = require("child_process");

// Odin's cache key contains only the overlay path, not its content, so the
// file name carries the sha256 of the JSON text. Only empty replacements are
// allowed because a hidden real source file could change without notice.
function write_overlay(repo_root, replace) {
	const sorted = {};
	for (const key of Object.keys(replace).sort()) {
		if (replace[key] !== "") {
			throw new Error(`overlay replacement must be empty: ${key}`);
		}
		sorted[key] = "";
	}
	const text = JSON.stringify({ Replace: sorted });
	const digest = crypto.createHash("sha256").update(text).digest("hex").slice(0, 16);
	const dir = path.join(repo_root, "build", "overlays");
	const file = path.join(dir, `${digest}.json`);
	if (fs.existsSync(file)) {
		return file;
	}
	const temp = `${file}.${process.pid}.tmp`;
	fs.mkdirSync(dir, { recursive: true });
	fs.writeFileSync(temp, text);
	try {
		try {
			fs.renameSync(temp, file);
		} catch (err) {
			if (!fs.existsSync(file)) {
				throw err;
			}
		}
	} finally {
		try {
			fs.unlinkSync(temp);
		} catch (_err) {
			// Rename already moved the temporary file.
		}
	}
	return file;
}

function run_cached_odin(args, out_path, repo_root) {
	const temp_out = path.join(repo_root, `.onaz-build-${process.pid}-${path.basename(out_path)}`);
	const result = spawnSync("odin", [...args, "-internal-cached", `-out:${temp_out}`], {
		stdio: "inherit",
		cwd: repo_root,
	});
	try {
		if (result.status === 0) {
			fs.copyFileSync(temp_out, out_path);
		}
	} finally {
		try {
			fs.unlinkSync(temp_out);
		} catch (_err) {
			// The build failed before writing the temporary output.
		}
	}
	return result;
}

module.exports = { write_overlay, run_cached_odin };
