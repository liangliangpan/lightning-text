# Branch naming

In this project, developers use `master` to mean `main`. Always use `main`
for those requests. Never create a separate `master` branch.

# Performance is the primary architectural constraint

Keep cold launch fast, editing responsive, memory use low and idle CPU near zero. Preserve
the native text path and lazy loading of WebKit, previews, plug-ins and other optional work.
Avoid unnecessary copies of large documents, background polling and work on inactive tabs.

Any design likely to cause a substantial performance regression requires explicit human
review and a decision on the trade-off before adoption. Present the expected user benefit,
lower-cost alternatives and measurements or estimates of the impact. Do not silently accept
a regression for implementation convenience.

Compare release builds on the same machine with the same workloads. Check startup, typing
and tab switching, large files and long lines, peak and resident memory, idle CPU and bundle
size where relevant. Repeat measurements and report variability. Treat small differences
within run-to-run noise accordingly.

# Keep self-tests out of the shipping app

Register new self-test commands inside `#if DEBUG || LIGHTNINGTEXT_TESTS` in
`src/mac/sources/lightning_text/main.swift`. Use a literal check such as
`arguments.contains("--exampletest")` so `src/mac/tools/regression.py` discovers it.
Keep test runners and fixtures out of production call paths and bundled resources.
This lets the optimizer remove test-only code without dropping user features.
Keep `--bench` and `--preview` available in normal Release builds for smoke checks.

Run commands from the repository root on a logged-in Mac.

1. During development, build with `./src/build.sh debug` and run the relevant
   checks for each feature using an isolated test profile. See
   [Verification harnesses](GUIDE.md#verification-harnesses) for individual commands.
2. After all features are ready, run `./src/build.sh release` followed by
   `python3 src/mac/tools/regression.py`. The script checks the signed shipping app
   first, then runs the suite in a temporary Release copy built with
   `-Xswiftc -DLIGHTNINGTEXT_TESTS`. Fix failures and verify the suite passes
   before committing. The optional `--smoke` flag runs only the shipping checks.
3. Debug and Release builds overwrite the same `build/mac/LightningText.app`.
   Install or package only the verified normal Release. Never enable
   `LIGHTNINGTEXT_TESTS` in the shipping build or distribute the temporary copy.
   As a quick check, the shipping executable must reject `--selftest` with exit
   status 2. When producing a DMG, run `./src/mac/tools/package_dmg.sh` against
   that same verified app.

Before committing app changes, compare the executable and signed app with the
previous Release on the same platform and architecture. Compare DMGs using the
same compression settings when packaging. If size grows significantly, report
the sizes, delta, cause and optimization options, then wait for confirmation
before committing or pushing.

# Testing AI Hub sync with two Macs and a Paseo client

Run this focused check for changes to Host routing, pairing, grants, reconnect,
cross-device state, subscriptions, remote files, scratchpad sync or the mobile
plug-in. The full regression runs `ai_service_test.py` but does not run the
Paseo SDK suite. Use a Debug build during development and repeat affected
interoperability checks against the normal Release helper before shipping.
Keep the single full regression at the end of development.

From the repository root, use Node 24 and npm with the app just built by
`./src/build.sh debug` or `./src/build.sh release`. Rebuild after changing
`scratch-mobile.js` or `scratch-core.js` because Rust embeds the phone bundle.
Copy the runner beside its temporary `node_modules` for ESM resolution. Package
installation needs registry access or a populated cache. The tests use loopback
and fixture harnesses, require no real account and consume no model quota.

```sh
(
  set -eu
  helper="$PWD/build/mac/LightningText.app/Contents/Helpers/LightningTextAI"
  test -x "$helper"
  work="$(mktemp -d "${TMPDIR:-/tmp}/lt-paseo.XXXXXXXX")"
  trap 'rm -rf -- "$work"' EXIT
  mkdir "$work/home" "$work/tmp"
  npm install --prefix "$work" --ignore-scripts --no-audit --no-fund \
    @getpaseo/client@0.21.5 @getpaseo/protocol@0.21.5 @getpaseo/relay@0.21.5 ws@8
  cp src/mac/tools/ai_paseo_test.mjs "$work/"
  export HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp/"
  node src/mac/tools/ai_scratchpad_test.mjs
  node "$work/ai_paseo_test.mjs" "$helper" "$PWD/src/mac/tools/ai_service_test.py"
)
```

Require exit status 0. Check the relevant pass lines, including `Two Hosts
and phone` and `Paseo Host client pairing`. Run `ai_scratchpad_test.mjs` alone
for fast deterministic checks of debounce, idle traffic, single-flight writes,
lost acknowledgments, restart, conflicts and attachment links.

## Extending the integration test

- In `src/mac/tools/ai_paseo_test.mjs`, `launch()` starts a real helper for
  Mac A. `call(action, options)` uses its JSON stdio interface. `launch(laptop,
  hostEvents)` starts Mac B with a separate profile, database and credentials.
  `hub(...)` addresses B. Use `remoteStart` with the ephemeral `127.0.0.1` relay,
  add A's test offer and password with `hostAdd`/`hostEdit` on B, and wait
  for `hostList` to report connected. `onServer(...)` routes a chat operation
  from B to A. Scratchpad selection is independent of the chat Host.
- The phone is the real Paseo `DaemonClient` SDK connected to the local relay.
  Use `mobilePad(input)` for direct phone → A, `remotePad(input)` for B → A,
  and `selectPad(host)` then `viaPhone(via,input)` for phone → B → A. Start
  with `get` and use its book ID. Subscribe before the write, await subscription
  readiness and use `until(...)` for the revision hint. Read back the state from
  a different endpoint. Reverse the direction and check the actual content,
  revision and event source. For attachments compare downloaded bytes, retry
  a chunk and verify that removing a link preserves retained history.
- Exercise a restricted client as well as Full Access. Check that stale
  book IDs, offline targets and forwarding cycles cannot write to another
  note. Restart only the fixture helper using its original profile and check
  resubscription and isolation. Release subscriptions, close clients and stop
  fixture processes in `finally`. Never reuse the user's pairing, print secrets
  or stop their live service for these tests.

## Checking the UI

Run the Debug app's `--aitest` with a fresh temporary HOME, CFFIXED_USER_HOME
and TMPDIR for Mac WebKit, picker and file actions. The SDK suite exercises
the wire protocol. To also run the mobile picker scenario, add
`react@19 react-test-renderer@19 zod@4` to the same npm install in the
subshell above. Before running the SDK test, copy
`src/mac/tools/ai_mobile_picker_test.mjs` beside `ai_paseo_test.mjs` and
`export LT_TEST_PAD_PICKER=1`. Look for the `Mobile picker` pass line. The
test injects selected files into the embedded page, checks byte identity and
the adaptive upload window (3 initially, 2–10 in flight), simulates a lost
acknowledgment, and verifies JSON
fallback, recovery, and isolation after switching hosts. When measuring
upload speed, compare identical payload sizes over the same route. Simulate
round-trip delay and a shared upstream bandwidth cap separately. A loopback
result does not measure the public relay or a real phone.
For additional phone UI changes, also mount the catalog's
`padPlugin.clientBundle` in a temporary copy of the runner after `startLaptop`
connects. Use matching React 19 and `react-test-renderer` versions plus Zod 4
inside the same temporary project. Stub React Native views, AppState,
FlatList and SidebarRow, capture `addScreen`, and route `client.rpc` and
`client.subscribe` to `invokePluginRpc` and `observePluginRpc` on `via`.
Use `act` to edit, switch targets, expand a card, remove one of two references,
then read back on A and unmount. Use only the bundle from the local test build.
Report this as simulated UI coverage. Native layout, gestures, approval prompts
and OS file pickers need a real device. See [AI Hub verification](src/mac/aihub/README.md#local-verification).

# Temporary files during development and testing

By default, create a separate directory under the system temporary directory (`$TMPDIR`
on macOS) for each run. Keep temporary screenshots, helper scripts, test profiles,
fixtures and scratch logs there. Clean them up when testing finishes, including after
a failed run. Only test reports may remain in the system temporary directory for
automatic cleanup by the OS. Keep these files out of Git.

# Plug-in protocol

Whenever a change affects the plug-in protocol, finish the implementation by updating `plugins/README.md` in the same commit. Document the final manifest fields, SDK behavior, permissions, errors and compatibility changes that apply. Use public, reproducible examples.

Rebuild the app and verify that `Contents/Resources/Plugin-Protocol.md` matches the guide and opens in preview from both Help and Settings → Plug-ins.
