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

# Temporary files during development and testing

By default, create a separate directory under the system temporary directory (`$TMPDIR`
on macOS) for each run. Keep temporary screenshots, helper scripts, test profiles,
fixtures and scratch logs there. Clean them up when testing finishes, including after
a failed run. Only test reports may remain in the system temporary directory for
automatic cleanup by the OS. Keep these files out of Git.

# Plug-in protocol

Whenever a change affects the plug-in protocol, finish the implementation by updating `plugins/README.md` in the same commit. Document the final manifest fields, SDK behavior, permissions, errors and compatibility changes that apply. Use public, reproducible examples.

Rebuild the app and verify that `Contents/Resources/Plugin-Protocol.md` matches the guide and opens in preview from both Help and Settings → Plug-ins.
