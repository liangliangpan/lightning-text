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

# Temporary files during development and testing

By default, create a separate directory under the system temporary directory (`$TMPDIR`
on macOS) for each run. Keep temporary screenshots, helper scripts, test profiles,
fixtures and scratch logs there. Clean them up when testing finishes, including after
a failed run. Only test reports may remain in the system temporary directory for
automatic cleanup by the OS. Keep these files out of Git.

# Plug-in protocol

Whenever a change affects the plug-in protocol, finish the implementation by updating `plugins/README.md` in the same commit. Document the final manifest fields, SDK behavior, permissions, errors and compatibility changes that apply. Use public, reproducible examples.

Rebuild the app and verify that `Contents/Resources/Plugin-Protocol.md` matches the guide and opens in preview from both Help and Settings → Plug-ins.
