# Future work: how we choose it, and in which order

Status: steps A to E approved by the owner on 2026-12-28; after E the owner reviews ono. This is about all future work, so it is not part of the [docs plan](docs-plan.md).

## 1. No endless building loop

First decide which API to build, then build only that.

```
 idea ──> API sketch ──> owner's yes ──> build ──> docs + examples ──> DONE
   ^      (one page:          │                                          │
   │       for whom?          no ──> backlog                             │
   │       what not?)                                                    │
   └──────────────────── the next idea starts only here ─────────────────┘

 At most one key library is in work at a time.
```

## 2. Order of the next work

The parts are explained in the [docs plan](docs-plan.md).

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
