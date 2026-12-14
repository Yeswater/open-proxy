# Third-party notices

## mihomo (Clash.Meta)

- Upstream: https://github.com/MetaCubeX/mihomo
- License: GPL-3.0
- open-proxy bundles and drives mihomo at runtime. The mihomo binary is not stored in this repository; local builds fetch a pinned upstream release (or use a binary you supply), and Release packages are built by CI with a pinned, checksum-verified upstream binary. When distributing built artifacts with mihomo, comply with the GPL including source-code availability.

## Geo data

- Common sources: MetaCubeX/meta-rules-dat, v2fly/domain-list-community, MaxMind GeoLite data.
- The data files are not stored in this repository. Builds download pinned-by-SHA-256 geo data from MetaCubeX/meta-rules-dat. Check their licenses if you redistribute them.

This project itself is licensed under GPL-3.0. See `LICENSE`.
