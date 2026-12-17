---
name: naming
description: Package naming rule to avoid collisions with Odin core packages using an "n" prefix
metadata:
  type: project
---

Decided 2026-12-17 by the owner: when an Onaz package name would collide with an Odin `core:` package (now or if Odin adds one later), prefix the package name with `n` (short for Nazmul + library name)—for example `nimage` instead of `gfx_image`, or `nhttp` if Odin ever adds `core:net/http`.

**Why:** keeps package names short, consistent, and collision-free across `core:` and `onaz:` without awkward prefixes like `gfx_`.

**How to apply:** use the `n<name>` convention for new packages that collide with `core:` packages, and when renaming an existing package after Odin adds a matching stdlib package. Do not rename existing packages silently; ask before refactoring.
