# Onaz

<!-- impeccable:product-schema 1 -->

## Platform

Native desktop: Windows, Linux (Wayland), and later macOS. One default
control style across platforms. The planned browser gallery is a separate
host for the same components.

## Users

Odin developers integrating reusable packages into their own applications
and contributors checking a component in isolation.

## Product purpose

Onaz extends Odin with independent, lightweight packages. The UI library
lets applications own the event loop, memory and presentation. Its
playground should make the actual component being shipped easy to test.

## Operating context

The planned native playground and its justfile belong to this repository.
Developers should be able to open the inspector directly on one component,
modify its properties, exercise pointer and keyboard input, observe events
and restore the starting state without launching another application.

## Product principles

- Use the same component implementation in the inspector and in apps.
- Provide a modern desktop default with clear focus, pressed and disabled
  states. Light and dark palettes share the same geometry and behavior.
- Let applications replace defaults without rewriting input or layout.
- Keep optional variants opt-in. Verify a minimal release does not carry
  unused renderers or the inspector's catalog.

## Current implementation

[UI core](ui/README.md) · [Theme](ui/theme/README.md) · [Tasks](task/README.md)
