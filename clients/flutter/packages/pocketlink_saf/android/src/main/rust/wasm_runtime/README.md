# PocketLink embedded WebAssembly runtime proof of concept

This crate embeds Wasmer 7.5.0 with its Cranelift backend in a separate Android
JNI library. It is built for `arm64-v8a` and `x86_64`, matching PocketLink's
physical Android and Waydroid targets.

The current JNI surface is intentionally limited to a smoke-test contract:
load a small, import-free module and invoke an exported `add_one(i32) -> i32`
function. It is not a workload runner and is not connected to the hosting API,
deployment lifecycle, or Android runtime catalog.

## Build

From `clients/flutter`, with Android NDK 27.3.13750724 and cargo-ndk 4.1.2:

```sh
cargo ndk -t arm64-v8a -t x86_64 -P 30 \
  -o packages/pocketlink_saf/android/src/main/jniLibs \
  build --release \
  --manifest-path packages/pocketlink_saf/android/src/main/rust/wasm_runtime/Cargo.toml
```

The Flutter CI APK lane builds both ABIs. The Android 11 instrumentation lane
builds and executes the x86_64 library on an API 30 emulator.

## Deliberate limitations

- No WASI/WASIX imports, sockets, host functions, filesystem access, or process
  creation are exposed.
- No untrusted production workload may be run through this smoke-test bridge.
- The 4 MiB module-input cap is only an input-size guard; it is not a memory,
  instruction, stack, or wall-clock execution limit.
- The current test function has no imports and is not representative of a web
  server workload.
- Android Node.js, Python, Go, and PHP availability remains false. The hosting
  runtime catalog must not be changed based on this proof of concept.

Before workload execution is considered, add and test instruction metering,
hard memory and stack limits, cancellation/deadline enforcement, per-app
filesystem isolation, a restricted network host interface, and lifecycle
integration. Verify the engine on physical ARM64 hardware as well as x86_64
Waydroid; CI emulator success alone is insufficient.
