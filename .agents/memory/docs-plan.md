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

## 3. The source: YAML in small files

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

## 4. The output: many small files

```
NOW

  YAML ──> docs-data.json (2.1 MB) ──> loaded as one piece

NEW

           ┌──> menu.json          one per library   ──> loaded with the library
           ├──> <page>.json        one per page      ──> loaded with the page
  YAML ────┤
           ├──> search.json        one file          ──> loaded on search
           └──> llms.txt           one per library   ──> read by AI agents
```

What an AI agent reads:

```
/llms.txt                 list of the libraries, one line each
   │
   └──> /ono/llms.txt     1. rules
                          2. right names and signatures
                          3. examples that compile
                          4. common mistakes
```

## 5. Cleaning old text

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

## 6. No endless building loop

```
 idea ──> API sketch ──> owner's yes ──> build ──> docs + examples ──> DONE
   ^      (one page:          │                                          │
   │       for whom?          no ──> backlog                             │
   │       what not?)                                                    │
   └──────────────────── the next idea starts only here ─────────────────┘

 At most one key library is in work at a time.
```

## 7. Order of work

```
 A  fix wrong names and examples
 │
 B  small YAML files, split JSON
 │
 C  ono complete: landing page + docs      <── the model for the others
 │
 ■  STOP: the owner reviews ono
 │
 D  main page
 │
 E  valo, clio
 │
 F  ui, chain, pack
```
