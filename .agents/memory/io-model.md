---
name: io-model
description: Decided I/O model for Onaz protocol packages (sans-I/O core + thin drivers)
metadata:
  type: project
---

Decided 2026-12-16 by the owner: every protocol package (net/ssh, net/sftp,
db/postgres, db/mysql, the future TLS core) has a sans-I/O core
and thin drivers: async on onaz:net/loop, blocking on core:net. core:nbio
stays unused.

**Why:** one core serves both drivers, it can be tested without a network, and
it matches the AGENTS.md "Core / Backend Isolation" rule. The owner also asked
that the extra call layer must not slow the code. A benchmark showed the
protocol logic is 5.2% of a socket read, and one call is about 0.04%
(docs/benchmarks.md, 2026-12-16).

**How to apply:** follow "I/O model" and "Speed rules for the core/driver
boundary" in docs/port-plan.md. Cross the boundary once per buffer, never per
byte. Make no copies and no allocation per event. Benchmark each core alone
and through each driver.

Open: the existing TLS packages (core:crypto/tls, onaz:crypto/tls12) own the
socket, so async TLS needs a new sans-I/O TLS core. See [[port-plan]].
