# Let AI learn Onaz

Status: plan, not started. Written 2026-12-14.

## Goal

Humans and AI agents should understand the Onaz paradigm and write
correct Onaz code. There are two ways to reach them:

1. **Lookup now.** Agents read our docs while they work: Context7,
   `llms.txt`, `AGENTS.md`, and the repo itself. We control this, so it
   works today.
2. **Training later.** Future models may learn Onaz from public code
   and docs. Nobody outside the AI labs controls what goes into
   training, so we can only make Onaz easy to find, easy to collect and
   worth keeping.

Lookup is the reliable way, and training is a bonus. Both depend on the
same thing: a clear written paradigm.

## Problem today

- **The design contract lives outside this repo.** The Onaz design docs
  are in the FDM repo under `docs/onaz/`: `overview.md`, `design.md`,
  `ui-core.md`, `components.md` and `api-sketch.md`. `ui/README.md`
  points there, so anyone who reads Onaz alone (a human, an agent or a
  crawler) never sees the contract.
- **The root README says nothing about what Onaz is.** It opens with
  "try the playground" and a canvas example.
- **The core ideas are buried.** Immediate-style calls over a retained
  tree, caller-owned storage, staged and committed frames with
  rollback, and provisional results each get one sentence inside the
  776-line `ui/README.md`.
- **Agents fall back on habits from other libraries.** A model that
  does not know these rules writes Onaz code as if it were Dear ImGui
  or a retained toolkit. The code looks plausible but breaks our
  contracts. For example, it applies side effects as soon as `button`
  returns true, instead of after a committed frame.

## Plan

### Step 1: paradigm doc (`docs/paradigm.md`)

One file, linked first from the root README. It must work for a reader
who has never seen Onaz.

1. **Identity.** One paragraph on what Onaz is and is not. It is not a
   framework: it owns no event loop and no threads, and it allocates
   nothing behind the caller's back.
2. **Core ideas, each with its reason:**
   - caller-owned memory
   - the host owns the loop
   - immediate-style calls build a retained tree
   - frame lifecycle: begin → build → end → present → ack
   - provisional results and rollback
   - damage-driven repaint
   - zero idle cost
   - scale in permille
   - theme tokens
3. **Mental model diagram.** Who owns what and who calls whom: app ↔
   host ↔ `ui` ↔ `gfx/canvas` ↔ `platform`.
4. **Rules as do/don't pairs**, short enough for an agent to apply.
5. **Common mistakes**, with the wrong code next to the right code.
6. **Coming from other libraries.** How Onaz differs from Dear ImGui,
   microui and retained toolkits. Models already know those libraries,
   so a comparison corrects their defaults fastest.
7. **Glossary:** node, frame, commit, damage, host, overlay, scale ‰,
   token.

Source material: FDM `docs/onaz/ui-core.md` and `design.md`, plus the
package READMEs. Write nothing that the code and those docs do not
support.

### Step 2: move the design docs into Onaz

- Move FDM `docs/onaz/*.md` into `onaz/docs/`, so the library carries
  its own contract.
- In FDM, keep only `docs/onaz/README.md`, pointing to the Onaz docs,
  plus any FDM-specific host notes (`docs/code/onaz-host.md` stays in
  FDM).
- Fix every link that pointed at the old paths: `ui/README.md`, FDM
  docs, and `.agents` files.

### Step 3: package READMEs

- Each package README opens with two or three lines on how the package
  fits the paradigm, and links to `docs/paradigm.md`.
- `ui/README.md` keeps its API detail. It stops being the only place
  where the core ideas are written down.

### Step 4: agent entry points

- **`AGENTS.md`** at the Onaz root: what Onaz is, the paradigm link,
  the hard rules (caller memory, no hidden allocation, frame contract,
  OS code only in backends), and the gate commands (`just check`,
  `just check-cross`, `just test`). Add `CLAUDE.md` with a one-line
  pointer to `AGENTS.md`.
- **`llms.txt`** at the Onaz root (and later at the docs-site root): a
  plain-text index with one line per doc, paradigm first.

### Step 5: worked examples

- Small runnable examples, each showing one idea: a minimal host loop,
  a staged side effect after commit, a scroll list with virtualization,
  an overlay menu, theme and scale switching.
- Tests should read like usage examples. Name them after behaviour, not
  after the implementation.
- Keep a `CHANGELOG.md`, so a model can tell old APIs from current ones.

### Step 6: publish (needs the owner's yes)

- The repo lives on GitHub (`Naz-Ovh/odin-onaz`) under the zlib
  license. It must be public to be crawled or indexed. Keep its URLs
  stable and do not rename or move it.
- Generate API docs with `odin doc` at build time and publish them as
  static HTML. Keep `robots.txt` open and add no `noai` meta tags.
- Submit the repo to Context7, so agents with that tool fetch current
  Onaz docs.
- Archive the repo at Software Heritage.
- Get linked from outside: an Odin package list, the Odin community,
  and a blog post about building a UI library in Odin.

## Done when

- A new agent given only the Onaz repo writes a correct minimal host
  loop and a button with a staged side effect, with no hints.
- No Onaz doc points into the FDM repo for the Onaz contract.
- `llms.txt`, `AGENTS.md` and `docs/paradigm.md` exist and link to each
  other.

## Open decisions (owner)

- Whether to move the FDM `docs/onaz/` files or copy them (move is
  recommended: one source of truth).
- Docs site host and domain, before step 6.
- Context7 submission and any outside posts are public actions and need
  the owner's yes.
