# MediaRemote adapter

- Upstream: https://github.com/ungive/mediaremote-adapter
- License: BSD-3-Clause (see LICENSE)
- Source commit: see repository history for the vendored copy date 2026-12-20
- `MediaRemoteAdapter.framework` is built arm64 from the upstream `src/` sources with clang (see upstream README).
- Loaded through the signed system `/usr/bin/perl` because macOS 26+ restricts direct MediaRemote access by unsigned helpers.
