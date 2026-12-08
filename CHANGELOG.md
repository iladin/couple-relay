# Changelog

## [0.2.0](https://github.com/iladin/couple-relay/compare/v0.1.0...v0.2.0) (2026-12-08)


### Features

* **ci:** add coverage gate, MCP conformance suite and testing docs ([374335c](https://github.com/iladin/couple-relay/commit/374335c7a8db59ae361b0a16e5adb956b13cb142814fb2bb227a1fd46d35b269))
* **deploy:** compose files and systemd socket-activation units ([620d4c3](https://github.com/iladin/couple-relay/commit/620d4c31ab74eba68eac4adea38c306edcec8b1dfcfbbc1986857af15a09b231))
* libobs instrumentation, GET /healthz and version stamping ([ab469a9](https://github.com/iladin/couple-relay/commit/ab469a9d41c6c6439e7c8e1dd802418fd433003b7094f940c32347db020b59b9))


### Bug Fixes

* **ci:** coverage script handles per-unit gcda files after the refactor ([e6ab7e6](https://github.com/iladin/couple-relay/commit/e6ab7e6c397729ac54ad4515f11f43b2dd09b2d617aaa99f265b4377bd78f812))
* use ISO COMP-5 types (packaged gcobol rejects BINARY-LONG); fix pre-commit and scorecard pins ([0ebf732](https://github.com/iladin/couple-relay/commit/0ebf7325be0b8db628146e8c9ed87b7f09bb55852c5b432dabcdd7319fcf8665))
* validate Host and Origin headers (MCP DNS rebinding protection) ([c2378cb](https://github.com/iladin/couple-relay/commit/c2378cb63dc2378614702f0dd3f716ba56ff39f6bb50e5b05c9dd2248e582571))
