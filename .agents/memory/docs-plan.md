# Docs plan (2026-12-28)

Status: proposed to the owner, waiting for a yes. Nothing is built yet.

## 1. The website

Each key library gets its own brand, landing page and docs.

```
odin-onaz.com
│
├── /                    main page: what Odin-Onaz is and why it exists
│                        for users and for contributors
│
├── /ono                 landing page: web servers
│   └── /ono/docs/       menu with ono only
├── /valo                landing page: validation
│   └── /valo/docs/
├── /clio                landing page: command line apps
│   └── /clio/docs/
├── /ui                  landing page: user interfaces (locked style stays)
│   └── /ui/docs/
├── /chain               landing page: evm, solana, sui, wallet
│   └── /chain/docs/
├── /pack                landing page: installers and packages
│   └── /pack/docs/
│
└── /docs                all other packages: net, db, encoding, crypto, gfx
                         old links redirect to the new pages
```

## 2. The pages of one key library

Every key library answers the same questions in the same order.

```
/ono/docs
│
├── start          install, first program, run it
├── think          how to think in this library, and what it is not
├── why-fast       where the speed comes from, how it was measured
├── decisions      what was chosen, what was rejected, and why
├── guides/        one page = one job, two or more examples that compile
│   ├── routing
│   ├── middleware
│   ├── websocket
│   └── ...
├── recipes/       complete small programs to copy
├── mistakes       wrong code next to right code
└── reference/     every public name, taken from the code
```

The path of a reader:

```
landing page ──> start ──> think ──> guides ──> recipes
 "why use it"    "it runs"  "I get it"  "my job"   "my app"
                              │
                              └──> why-fast, decisions   (for the curious)
```

## 3. Symbol docs: the most important part

An agent must understand an API from its symbol alone. It opens a guide only to learn how things work together.

Counted on 2026-12-28 (about; many of these names are internal helpers):

```
public names in lib/            16,900   ████████████████████
with a comment in the code       9,900   ████████████
with an entry in the docs        1,970   ██
```

**One source: the comment in the code.** The tool reads the code, so names and signatures cannot be wrong.

```
 lib/ono/extract.odin                 docs/content/ono/reference.yaml
 comment + signature + file:line      group, order, trap, short example
            │                                        │
            └───────────────┬────────────────────────┘
                            v
                    one entry per symbol
                            │
      ┌─────────────┬───────┴───────┬──────────────────┐
      v             v               v                  v
  website       AI text        command line       editor, on hover
  /ono/docs/    /ono/          onaz docs          (reads the comment)
  reference     symbols.txt    symbol ono.param
```

**Every entry has the same shape.** A line that has nothing to say is left out.

```
ono.param                                     lib/ono/extract.odin:16
──────────────────────────────────────────────────────────────────────
param :: proc(c: ^Ctx($S), name: string) -> (string, Res)

Does      Returns the decoded value of a route parameter.
Fails     400 when the route has no such parameter or its encoding is bad.
Memory    Valid until the request ends. Copy it to keep it.
Use       id := ono.param(c, "id") or_return
See       param_i64, query
```

**Every public name is listed**, in three groups, so an agent finds the right one first:

```
reference
├── main        what most programs need
├── advanced    lower-level control
└── internal    public in Odin, but not meant for programs
```

**The check stops missing docs:**

```
new or changed public name ──> has a comment? ──no──> check fails
                                    │
                                   yes ──> entry is made from the code
```

It starts with the libraries that are finished, and grows library by library.

## 4. How we write

```
every sentence ──> does it help the reader do or decide something?
                        │                     │
                       yes ──> keep           no ──> delete
```

| Don't write | Write |
| --- | --- |
| "A powerful, seamless way to handle parameters." | "Returns the decoded value of a route parameter." |
| "It is important to note that memory is managed." | "Valid until the request ends." |
| "Blazingly fast." | A number, with the test that measured it. |
| "This function is used to send JSON." | "Answers with `value` as JSON." |

- Say what it does first, then when it fails, then who owns the memory.
- Short sentences, common words, one idea in each sentence.
- No introduction, no summary, no praise, no repeating of the signature in words.
- One word for one thing, everywhere.
- What we don't know or didn't measure, we don't claim.

## 5. Where examples go

```
guides      ──> full examples: "do this job", each one compiles in the check
recipes     ──> complete programs
mistakes    ──> wrong way next to right way, with the reason
reference   ──> one line of use, only when the signature is not enough
think       ──> small pieces that show the idea
```

A mistake looks like this:

```
WRONG                                      RIGHT

buf: [64]u8                                s := fmt.aprintf("Hi %s", name,
s := fmt.bprintf(buf[:], "Hi %s", name)        allocator = c.arena)
return ono.text(200, s)                    return ono.text(200, s)

Why: `text` does not copy. `buf` is gone when the handler returns.
     `c.arena` lives until the answer is sent.
```

The check also compiles the RIGHT side of every mistake.

## 6. The source: YAML in small files

```
NOW                                NEW

docs/content/                      docs/content/
├── index.yaml                     ├── index.yaml
├── pages/                         ├── ono/
│   ├── web-ono.yaml    30 KB      │   ├── site.yaml       brand, landing, menu
│   ├── web-valo.yaml   32 KB      │   ├── start.yaml
│   └── ... about 70 files         │   ├── think.yaml
└── packages/                      │   ├── guides/
    ├── ui.yaml         36 KB      │   │   ├── routing.yaml
    └── ...                        │   │   └── websocket.yaml
                                   │   └── recipes/
                                   ├── valo/   clio/   ui/   chain/   pack/
                                   └── packages/           all other packages
```

## 7. The output: many small files

```
NOW

  YAML ──> docs-data.json (2.1 MB) ──> loaded as one piece

NEW

           ┌──> menu.json          one per library   ──> loaded with the library
           ├──> <page>.json        one per page      ──> loaded with the page
  YAML ────┤
           ├──> search.json        one file          ──> loaded on search
           └──> llms.txt           one per library   ──> read by AI agents
                symbols.txt        one per library

  code ────────> symbol entries    one small file per package
```

What an AI agent reads:

```
/llms.txt                      list of the libraries, one line each
   │
   ├──> /ono/llms.txt          rules, common mistakes, list of guides
   │
   └──> /ono/symbols.txt       every public name with its entry   <── usually enough
```

## 8. New theme and layout

Clean and quiet: the text and the code are the design.

```
┌──────────────────────────────────────────────────────────────────────┐
│ ◆ ono ▾      Docs   Reference   Examples        [ Search  Ctrl K ]  ◐ │
├───────────────┬──────────────────────────────────────┬───────────────┤
│ Start         │ Guides / Routing                     │ On this page  │
│ Think         │                                      │               │
│ Why fast      │ Routing                              │ Parameters    │
│               │ Match a path and read its parts.     │ Groups        │
│ GUIDES        │                                      │ Mistakes      │
│ ▌Routing      │ ┌──────────────────────────── copy ┐ │               │
│  Middleware   │ │ ono.get(&app, "/users/:id", ...) │ │ Copy for AI   │
│  WebSocket    │ └──────────────────────────────────┘ │ Edit page     │
│               │                                      │               │
│ REFERENCE     │ `param` returns the decoded value.   │               │
│               │ ← Think               Middleware →   │               │
└───────────────┴──────────────────────────────────────┴───────────────┘
   ▾ switches the library       hover on a symbol shows its entry
```

Landing page of a library:

```
┌──────────────────────────────────────────────────────────────────────┐
│  ono                                       ┌───────────────────────┐ │
│  One sentence that says what it is.        │ the smallest program  │ │
│  [ Start ]  [ Reference ]                  │ that really runs      │ │
│                                            └───────────────────────┘ │
│  measured numbers: requests/s │ CPU per 1000 requests │ memory       │
│  how it is fast: one drawing                                         │
│  what it does, and what it does not do                               │
└──────────────────────────────────────────────────────────────────────┘
```

| Part | Choice |
| --- | --- |
| Colours | white and near black, one accent colour for each library, light and dark |
| Accent | ono orange, valo blue, clio violet, ui green, chain teal, pack amber; each is tested for contrast |
| Text | Inter 16 px, lines 1.7, at most 72 characters wide (new font file, needs a yes) |
| Code | JetBrains Mono, as today |
| Shape | 8 px corners, thin lines, no shadows on the page, no boxes around plain text |
| Phone | the menu becomes a drawer, code scrolls inside its own box |
| Not used | gradients, glow, rows of icon cards, moving backgrounds, invented quotes |

The locked style of `onaz:ui` is for apps and does not change.

## 9. Cleaning old text

```
              ┌─ wrong name or example ──> check the code ──> fix
old text ─────┼─ explained twice ────────> keep one place ──> link to it
              └─ finished or old plan ───> save open points ──> owner decides ──> delete
```

An audit on 2026-12-28 reported 72 wrong places. At least one report was wrong (`signer.local_destroy` does exist), so each one is checked against the code before a fix.

Suggested for deletion, waiting for the owner:

```
docs/
├── port-plan.md
├── ecosystem-plan.md
├── next-wave-plan.md
└── let-ai-learn.md
.agents/
└── ui-next-handover.md
```

## 10. No endless building loop

```
 idea ──> API sketch ──> owner's yes ──> build ──> docs + examples ──> DONE
   ^      (one page:          │                                          │
   │       for whom?          no ──> backlog                             │
   │       what not?)                                                    │
   └──────────────────── the next idea starts only here ─────────────────┘

 At most one key library is in work at a time.
```

## 11. Order of work

```
 A  fix wrong names and examples
 │
 B  symbol docs: tool reads the code, entries, check
 │
 C  small YAML files, split JSON
 │
 D  new theme and layout
 │
 E  ono complete: all symbols, guides, mistakes, landing page   <── the model
 │
 ■  STOP: the owner reviews ono
 │
 F  main page
 │
 G  valo, clio
 │
 H  ui, chain, pack, then all other packages
```
