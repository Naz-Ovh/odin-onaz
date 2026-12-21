# EIP-6963 explicit provider discovery

`discovery.js` is an optional, dependency-free, JS-only browser host helper for
EIP-6963 Multi Injected Provider Discovery. It is separate from `host.js` and
does not modify the host bridge or the Odin adapters. Importing it has no side
effects; under CommonJS it only populates `module.exports` and does not write a
browser global. Discovery starts only when the caller explicitly creates an
instance with an event target.

It is intended for an extension page or any explicit browser `EventTarget`
supplied by the application. It never reads `globalThis.ethereum`, never calls
a provider method, never attaches provider listeners, never renders DOM or
icons, and never automatically selects a provider.

## Host opt-in

Pass the discovery resolver as the existing `create_imports` provider option:

```js
const discovery = onazProviderDiscovery.create_discovery({
	target: window,
	maxProviders: 16, // optional, bounded by 32
	onUpdate(providers) {
		// Display provider metadata as untrusted text and let the user choose.
	},
});

const bridge = onazRpcHost.create_imports(wmi, {
	provider: discovery.provider_resolver(),
});

// Only an explicit caller choice makes a provider available to host.js.
if (discovery.select(providerUuid)) {
	// Open provider adapters normally.
}

discovery.close();
```

`host.js` resolves `options.provider` when an Odin provider channel is opened:
the selected provider's frozen request facade is returned only while this
discovery session is open and a provider has been explicitly selected. Before
selection, after `clear_selection()`, or after `close()`, the resolver returns
`null`, so a new host channel is not configured. Supplying the resolver
function also prevents `host.js` from falling back to `globalThis.ethereum`
(see `host.js` `resolve_provider`). Opening a host channel does not send a
request; requests happen only through the normal explicit Odin provider adapter
API.

An already opened host channel keeps the facade it resolved until the
application closes the adapter/channel; changing or clearing selection or
calling `discovery.close()` does not retarget or revoke an already opened
channel.

## API

`onazProviderDiscovery` (browser global) / `module.exports` (Node) exports:

| Export | Description |
| --- | --- |
| `create_discovery(options)` | Create an explicit discovery session |
| `EVENTS` | Frozen `{ ANNOUNCE, REQUEST }` EIP-6963 event names |
| `LIMITS` | Frozen field/count bounds documented below |

`create_discovery(options)` requires `options.target` to provide
`addEventListener`, `removeEventListener` and `dispatchEvent`. It registers one
`eip6963:announceProvider` listener on that target and dispatches one
`eip6963:requestProvider` event. No timers, polling or global listeners are
installed. Optional `options.maxProviders` is an integer from `1` to `32`
(default `32`); optional `options.onUpdate` is called after an accepted
announcement with a frozen metadata snapshot array.

Setup failures are visible: if `addEventListener` throws (including after
partially registering), `create_discovery` attempts to remove that exact
listener and rethrows. If the initial `requestProvider` dispatch throws,
listener removal and state cleanup run and `create_discovery` throws. It never
returns a half-open session.

The returned session exposes:

- `list()` — cached frozen array of frozen metadata snapshots in arrival order:
  `{ uuid, name, icon, rdns }`. Each provider's public info object is created
  once and reused by `list()`, `selected()` and `onUpdate`; no provider object
  is exposed.
- `selected()` — the same frozen metadata snapshot of the explicitly selected
  provider used by `list()`, or `null`.
- `select(uuid)` — explicit caller selection by valid UUIDv4 (canonical case
  normalized lowercase). Returns `false` for unknown/invalid UUIDs or after
  close. Never called automatically.
- `clear_selection()` — clears the explicit selection; returns whether one was
  set.
- `provider_resolver()` — returns a function suitable for
  `create_imports({ provider: ... })`. It returns the selected provider's
  frozen facade (`request`, plus lazy `on`/`removeListener` when both
  underlying event methods are supported) or `null`; a resolver retained after
  `close()` returns `null` (stale session-safe).
- `request_providers()` — explicitly dispatches one
  `eip6963:requestProvider` event. Returns `false` if closed or dispatch throws.
- `close()` — idempotent caller-driven close: marks the session closed, clears
  providers, cached list and selection, and calls `removeEventListener` exactly
  once for the exact listener registered by this session. It does not remove
  other sessions' listeners and does not invoke `onUpdate`.

All session state is per `create_discovery` instance. A closed session's old
resolver cannot resolve a provider from a newer session.

## Validation and bounds

Announcements are accepted only when the event has a `detail` object, `info`
object and non-null `provider` object/function with a callable `request`
function. Every property read is guarded; hostile getters, proxies, throwing
`request` getters and throwing callbacks are contained and never escape the
event listener.

| Field | Rule | Bound |
| --- | --- | --- |
| `uuid` | UUIDv4 string, version nibble `4`, variant `8/9/a/b`; normalized lowercase | exactly 36 characters |
| `name` | non-empty, non-whitespace string; no C0/DEL control characters | 1..128 UTF-8 bytes |
| `rdns` | reverse-DNS ASCII labels `[A-Za-z0-9-]`, at least two labels, labels 1..63, no leading/trailing hyphen, no empty labels | 3..253 bytes |
| `icon` | data URI for `image/png` or `image/svg+xml`, optional `charset=utf-8`/`charset=us-ascii`, optional `base64` last; base64 payload must have canonical length multiple of 4 and only trailing `=`/`==` padding; non-base64 payload must be visible ASCII URI text with complete `%HH` hex escapes | 12..65536 UTF-8 bytes |
| `provider` | non-null object/function whose `request` property getter yields a function, captured once into a frozen facade; event getters `on`/`removeListener` are read lazily only when explicitly accessed and only used when both yield functions | `request` checked once; event getters not read by announcement, selection, resolution or requests |
| entries | valid unique UUID entries; extra announcements over the limit are dropped | default 32, caller cap 1..32 |

Invalid metadata is dropped without notifying `onUpdate`. When the provider
limit is already full, an announcement is dropped before reading its metadata
getters. For an existing UUID, duplicate/spoof handling reads only identity to
detect the duplicate and skips its `name`, `rdns`, `icon` and `provider`
getters. Field bounds are checked before validation loops or storage.
`list()` returns a cached immutable snapshot array; repeated calls reuse the
same frozen array and frozen per-provider public info objects until an
announcement changes the list.

## Duplicate, spoofing and reentrancy behavior

- First valid announcement wins for a normalized UUID. Repeated identical
  announcements and conflicting/spoofed announcements with an existing UUID are
  ignored; the original metadata, provider facade and existing selection remain
  unchanged.
- New UUIDs beyond `maxProviders` are ignored before metadata parsing; the
  count cannot grow past the bound.
- Announcement order is arrival order; metadata is not sorted or trusted as
  ranking.
- Metadata parsing is guarded against reentrant announcements: a hostile getter
  that reenters before insertion cannot recursively parse or insert another
  announcement; that nested announcement is dropped. A close during parsing
  drops the current announcement and leaves the session closed.
- `onUpdate` runs after parsing is finished and the record is inserted.
  Legitimate nested announcements/`request_providers()` from `onUpdate` are
  accepted and may invoke nested `onUpdate` callbacks; throwing `onUpdate`
  exceptions are contained.
- `request_providers()`, `select()`, `clear_selection()`, throwing getters and
  `close()` from inside a getter or callback are contained. Duplicate
  announcements do not trigger extra `onUpdate` calls.

## Untrusted identities and security

EIP-6963 announcements are self-asserted. `uuid`, `rdns`, `name` and `icon` are
untrusted provider-supplied metadata, not authenticated identity. Valid syntax
does not prove wallet legitimacy; another provider can copy or spoof names,
UUIDs, rdns or icons. Use UUID as the session-local deduplication key, show
metadata only as untrusted text with explicit user confirmation, and never
inject `name` or `icon` as HTML or render icons automatically. This module
performs no DOM or icon rendering and only validates data URI syntax and size.

The module never accesses `globalThis.ethereum` or `document`, never sends
network requests and never calls `provider.request`; it only dispatches the
EIP-6963 `requestProvider` event on the caller-provided target in response to
explicit create/request calls.

During announcement validation, the provider's `request` property is read once
and captured into a frozen facade. The resolver returns that facade, so host
validation/opening never re-reads an untrusted `request` getter; a reentrant
getter cannot switch discovery selection or swap the request function during
host resolution. Only the provider explicitly chosen by `select(uuid)` is
passed through `provider_resolver()` to `host.js`.

### Optional provider events integration

The facade can be used with `provider_events_host.js` without changes to that
module or `host.js`. Its `on` and `removeListener` properties are lazy getters:
announcement parsing, selection, resolution, host provider open and normal
provider requests never read the underlying event getters. Only an explicit
`bridge_provider_event_open` access to the facade resolves the underlying
`on` and `removeListener` getters. If either is missing, non-callable or its
getter throws, both facade properties resolve to `undefined`, the getter error
is contained, no listener is attached and event open returns
`Unsupported_Transport` (`-2`).

When both underlying methods are callable, the pair is captured once and
exposed through stable facade functions. Calls preserve the original provider
as `this`, and no listener is attached until the event wrapper explicitly
subscribes the requested mask. Later cleanup calls the captured matching
`removeListener` function, so detach still works if underlying event getters
change or start throwing after open. The facade exposes no arbitrary provider
properties beyond `request`, `on` and `removeListener`.

**Trust boundary for an already opened provider:** once a host provider channel
is opened, `host.js` and the optional provider event wrapper retain the
resolved facade for that channel. Changing selection, clearing selection or
closing discovery does not retarget or revoke an existing channel or its event
subscriptions; a new `bridge_provider_open` uses the newly selected facade
only for a new channel. The caller must close the Odin adapter/host channel and
any event session when done. Treat the request and event methods captured for
an opened channel as trusted for that channel's lifetime even though metadata
and future provider behavior remain outside discovery's control. The
application remains responsible for user confirmation, display, provider trust
decisions and host adapter lifecycle.

## Tests

The deterministic dependency-free test uses a dummy `EventTarget`, hostile
metadata getters/proxies, global `ethereum`/`document` access traps, the
existing `host.js` `create_imports` provider resolver and the current
`provider_events_host.js` wrapper. It covers strict base64 padding and percent
escapes, full/duplicate getter skipping, reentrant parse guards, nested
`onUpdate`, resolver facade reentrancy, lazy event getter access, preserved
`this`, hostile event getter containment, stable matching detach, old opened
channels not switching on new selection, setup failure cleanup, no CommonJS
global side effects, exact close unregistration, no discovery-side provider
requests, and a bounded-session heap measurement with realistic metadata at
maximum provider caps:

```sh
node lib/chain/evm/rpc/browser/discovery_test.cjs
```
