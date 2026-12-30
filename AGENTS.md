# IRSPEEDY for macOS

This repository is private. Work on the macOS main branch. Treat the Windows
submodule as read-only reference, pinned to the revision in windows/README.md.
Never change the Windows repository or update that pin implicitly.

## Every authorized change

1. Read docs/codegraph/overview.md. Use `python3 tools/graph.py --impact PATH`
   to find callers and tests. Verify the actual source and upstream interfaces.
2. Keep the Persian UI simple. Show accurate connection state and measured
   latency. Never expose raw errors, credentials, implementation details or
   endpoint addresses in the UI or logs. Keep server pools and fair scheduling.
3. Preserve full tunnel and system proxy. Require explicit macOS approval for
   privileged service activation. Validate peer signatures and restrict the
   helper to the signed bundled core. Always release network settings on exit.
4. Add regression tests. Run relevant offline tests and regenerate the graph.
   Validate with `python3 tools/graph.py --check`. Never alter code to satisfy
   the generated map or skip a failing verification step.
5. Increase both semantic version and build number in pubspec.yaml for each
   delivered change set. Stage only reviewed files. Use
   `python3 tools/release.py "Change summary"` to increment, regenerate,
   check, commit and push. When using the GitHub connector, follow the same
   sequence manually with a checked parent and fast-forward only.
6. Monitor the macOS Release workflow for this commit. Resolve failures and
   increment again for fixes. No separate trial application builds. Only publish
   a universal DMG after all tests, Developer ID signatures, Apple acceptance,
   stapling, mounted image and Gatekeeper checks pass. Preserve the matching
   Throne source archive, notices and SHA256SUMS. Provide the verified GitHub
   asset link and version in the response. Report a blocker instead of a link
   if no signed release exists. Never use an unsigned fallback.

Keep signing keys, password material, operational configuration and real account
data out of Git, logs, tests, snapshots and public artifacts. Restrict changes
to the release workflow and inspect every executable dependency before release.

## Windows feature reviews

When checking feature parity or planning a Windows port, delegate the read-only
feasibility review to `mac_feature_auditor`. Its complete instructions are in
[the project role](.codex/agents/mac-feature-auditor.toml). If a client cannot
resolve project roles, use those instructions for a read-only subtask.
Verify sources, report implementation separately from platform feasibility, and
identify any permissions or device tests before promising a feature. A review
does not authorize implementation, changing system settings or a new release.
