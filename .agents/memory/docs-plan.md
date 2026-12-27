# Docs plan (2026-12-28)

Status: proposed to the owner, waiting for a yes. Nothing is built yet.

## Owner's wishes

- Key libraries (`ono`, `valo`, `clio`, `ui`, `chain`, `pack`) get their own branding, landing page and docs routes, such as `/ono` and `/ono/docs/`.
- The main page shows the overview and the purpose of Odin-Onaz, and attracts users and contributors.
- Each library explains its paradigm: how to think, why it is fast, what was decided.
- YAML stays the one source, split into small files with more examples for each menu entry.
- The JSON output is split into chunks, so the website stays fast.
- Old rules and outdated text go away.
- Decide first which API to build. No endless building loop.

## Proposal

1. **Pages of each key library:** start, think, why-fast, decisions, guides (one job per page, at least two examples that compile), recipes, mistakes, reference (names taken from the code).
2. **Source:** `docs/content/<library>/site.yaml` for brand, landing page and menu, and one small YAML file per page. All other packages stay under `/docs`. Old links redirect.
3. **Output:** one menu file per library, one JSON per page, one search file loaded on search, one `llms.txt` per library. Today everything is in one JSON file of 2.1 MB.
4. **Cleaning:** a wrong name is fixed from the code; a subject explained twice keeps one place; the owner decides before an old plan is deleted.
5. **Scope:** idea, one-page API sketch (for whom, what not), owner's yes, build, docs and examples, done. At most one key library in work at a time.
6. **Order:** A fix wrong names and examples; B small YAML files and split JSON; C ono complete as the model, then stop for the owner's review; D main page; E valo and clio; F ui, chain and pack.

An audit on 2026-12-28 reported 72 wrong places. At least one report was wrong (`signer.local_destroy` does exist), so check each one against the code before a fix.
