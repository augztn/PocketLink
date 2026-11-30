# Third-party notices

PocketLink Audio Core is developed by Augztn. The following third-party dependency is used by the native Rust core:

## rtrb 0.4.1

- Purpose: bounded, real-time-safe single-producer/single-consumer ring buffer used for PCM byte transport.
- Source: https://github.com/mgeier/rtrb
- Package: https://crates.io/crates/rtrb
- SPDX license expression: MIT OR Apache-2.0
- Scope: linked as a Cargo dependency; PAC does not copy or modify rtrb source.
- License texts: the upstream package distributes its MIT and Apache-2.0 license texts. The selected license terms and notices must be preserved in redistributed builds.

The dependency is deliberately limited to the SPSC queue primitive. PAC owns its PCM format model, session coordination, output contracts, platform integration and tests.
