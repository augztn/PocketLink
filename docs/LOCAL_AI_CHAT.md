# Local AI Chat

PocketLink provides an optional Local AI chat screen from **Explore → Local AI**. The existing provider connector remains available during the Host-managed migration. The target architecture is Host-owned GGUF downloads, model storage and local inference; the Client connects to the authenticated PocketLink Host API and does not download models or run inference.

## Supported connection shape

The configured API base URL is normalized to end in `/v1`. The client uses:

- `GET /v1/models` to test the connection and discover model IDs.
- `POST /v1/chat/completions` with Server-Sent Events (SSE) streaming. PocketLink reads OpenAI-compatible `data:` events and appends streamed `choices[0].delta.content` chunks as they arrive.

The provider must implement both endpoints and return the OpenAI-compatible response shapes. Provider versions can differ; if model discovery or chat fails, check that the provider's local API server is enabled and consult that provider's own endpoint documentation.

Providers that can expose this API include:

- [Uncensored Local AI Multiplatform](https://github.com/techjarves/Uncensored-Local-AI-Multiplatform)
- [PocketPal AI](https://github.com/a-ghorbani/pocketpal-ai)
- [Ollama](https://ollama.com/) (optional compatible local/LAN endpoint)

PocketLink does not assume PocketPal's API server is enabled or available in every build. In store builds, PocketPal's local API server is a PocketPal Plus feature; source builds and GitHub release APKs from the release after v1.23.0 include Plus features. Enable the API server in PocketPal and use its displayed address, port and API key. PocketPal supports streamed and non-streamed chat completions. See the [PocketPal local API server guide](https://github.com/a-ghorbani/pocketpal-ai/blob/main/docs/local-api-server.md).

Uncensored Local AI documents `http://127.0.0.1:4891/v1` as its local API base URL and supports SSE streaming. Its local API documentation says to use `local` as the API key when a client requires a non-empty key. This is a provider-specific value, not a PocketLink credential.

## Setup

1. Install and open the inference app on the same Android device, or run a compatible inference server on a trusted LAN computer.
2. Download/load a model inside that provider app.
3. Enable its OpenAI-compatible local API server.
4. Open PocketLink → Explore → Local AI → Provider settings.
5. Enter the provider's API base URL. For an on-device server bound to loopback, use the provider's loopback address; for a LAN server, use its reachable LAN address.
6. Enter an API key only if the provider requires one.
7. Select **Test & find models**, choose or enter the model ID, then save.
8. Start chatting.

Endpoint and model settings are stored with Flutter Secure Storage. The API key is stored there as well and is never written to PocketLink diagnostic events. Chat history currently remains in screen memory and is cleared when the screen is disposed or New conversation is selected.

## Boundaries and security

- Chat requests go directly from the Flutter client to the configured inference endpoint; they do not pass through the PocketLink host API.
- Use loopback for an on-device provider where supported. Do not expose an unauthenticated inference API to the public internet.
- For a LAN provider, use a trusted private network and the provider's authentication controls.
- HTTPS is preferred for remote endpoints. Plain HTTP should be limited to trusted local development/network environments.
- This chat is a local model interface, not an MCP client. It does not execute PocketLink host actions, access files, or call tools. Use a separate MCP-capable client/model for MCP workflows.
- Local inference can consume substantial RAM, CPU and battery. On low-memory phones, use a small quantized model and close other heavy apps. PocketLink does not claim a model is suitable until the provider reports it loaded and responds successfully.

## Host-managed runtime migration

The Android Host plugin now contains a pinned `llama.cpp` CMake dependency and a JNI boundary for loading a GGUF file, generating tokens, cancellation and unloading. The Host also has a shared model store at `Internal storage/PocketLink/AI Models`, an authenticated `GET /api/ai/models` inventory endpoint, `POST /api/ai/models/import` for validated multipart GGUF imports, `GET /api/ai/models/download?filename=...` for exporting an existing model, and `POST /api/ai/models/download` for HTTPS-only, resumable downloads into that folder. Imports are staged, checked for GGUF magic, and never overwrite an existing model; exports stream the original bytes and do not move the source file. Model inventory checks the GGUF magic header; a file is not loadable merely because its extension is `.gguf`. The Host Services screen now includes a Local AI model manager with Android document-picker import and Save As export. Import validates the GGUF magic header, refuses duplicates, and leaves the source file untouched. Export writes a separate copy through Android's document picker. The Host Services screen can load and unload a selected GGUF model through the pinned llama.cpp JNI runtime. Load/unload operations run on a dedicated worker thread, and loading checks Android's All files access permission and low-memory signal. The current default is a 1024-token context and two CPU threads. Generation, model metadata and robust memory preflight, authenticated OpenAI-compatible chat/SSE routes, and Client-to-Host connection remain pending. Do not treat the provider connector as migrated until those pieces are implemented and device-tested.

The shared model folder is intentionally outside app-private storage so compatible third-party apps can select the same GGUF files through Android's file picker. The Host API's existing password authentication and network access policy protect model inventory and download requests. Model download redirects must remain HTTPS. The initial native build is CPU-only. Context size is bounded to 256–4096 tokens and generation to 2048 output tokens; these are safety bounds, not a promise that every model within them fits a device. A real model-load preflight must account for available RAM, model metadata, context/KV cache and storage before the Host enables model loading.

## Implementation

The screen is implemented in `clients/flutter/lib/features/ai/local_ai_chat_screen.dart` and linked from the Explore grid in `clients/flutter/lib/features/home/explore_search_screens.dart`.

Developer credit: **augztn (aka nightx24)**.
