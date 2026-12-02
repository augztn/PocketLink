# Local AI Chat

PocketLink provides an optional Local AI chat screen from **Explore → Local AI**. The existing provider connector remains available during the Host-managed migration. The target architecture is Host-owned GGUF downloads, model storage and local inference; the Client connects to the authenticated PocketLink Host API and does not download models or run inference.

## Supported connection shape

The configured API base URL is normalized to end in `/v1`. The client uses:

- `GET /v1/models` to test the connection and discover model IDs.
- `POST /v1/chat/completions` with Server-Sent Events (SSE) streaming. PocketLink reads OpenAI-compatible `data:` events and appends streamed `choices[0].delta.content` chunks as they arrive.

The PocketLink Host now implements these endpoints for its loaded llama.cpp model. It also accepts compatible third-party providers. Provider versions can differ; if model discovery or chat fails, check that the provider's local API server is enabled and consult that provider's own endpoint documentation.

Providers that can expose this API include:

- [Uncensored Local AI Multiplatform](https://github.com/techjarves/Uncensored-Local-AI-Multiplatform)
- [PocketPal AI](https://github.com/a-ghorbani/pocketpal-ai)
- [Ollama](https://ollama.com/) (optional compatible local/LAN endpoint)

PocketLink does not assume PocketPal's API server is enabled or available in every build. In store builds, PocketPal's local API server is a PocketPal Plus feature; source builds and GitHub release APKs from the release after v1.23.0 include Plus features. Enable the API server in PocketPal and use its displayed address, port and API key. PocketPal supports streamed and non-streamed chat completions. See the [PocketPal local API server guide](https://github.com/a-ghorbani/pocketpal-ai/blob/main/docs/local-api-server.md).

Uncensored Local AI documents `http://127.0.0.1:4891/v1` as its local API base URL and supports SSE streaming. Its local API documentation says to use `local` as the API key when a client requires a non-empty key. This is a provider-specific value, not a PocketLink credential.

## Setup

### PocketLink Host

1. On the Host device, open Host → Services → Local AI → Available Models.
2. Tap **Download model** beside SmolLM2 360M Instruct or Qwen2.5 0.5B Instruct. The Host queues the HTTPS download into `Internal storage/PocketLink/AI Models`.
3. Open Downloads → Server to monitor download progress. When the job completes, return to Host → Services → Local AI and refresh the model list.
4. Tap the model's load control. Wait for the Host to report the model as loaded. You can also import a `.gguf` file or use **Download URL** for other models.
4. On the Client, open Explore → Local AI. PocketLink automatically reuses the active authenticated Host connection and discovers its loaded model.
5. Start chatting. The Client sends requests to the Host; it does not download the GGUF file or run inference locally.

The existing Host connection must use loopback (same device) or a Tailscale address (100.64.0.0/10 or Tailscale IPv6). The native API rejects ordinary LAN cleartext peers. The Local AI screen reuses the existing HTTP Basic Host session; the Host also accepts its existing server password as a Bearer token for compatible clients.

### Third-party provider

1. Install and open a compatible inference app on the same Android device, or run it on a trusted LAN computer.
2. Download/load a model inside that provider app.
3. Enable its OpenAI-compatible local API server.
4. In PocketLink → Explore → Local AI → Provider settings, select **Another provider** (the connected Host remains the default), then enter the provider API base URL and API key.
5. Select **Test & find models**, choose a model ID, save, and start chatting. Select **PocketLink Host** to switch back without losing the third-party provider configuration.

Third-party endpoint, model and API-key settings are stored with Flutter Secure Storage. The Host model selection is stored separately, so discovering a Host model does not overwrite the third-party model preference. The API key is never written to PocketLink diagnostic events. Chat history currently remains in screen memory and is cleared when the screen is disposed or New conversation is selected.

## Boundaries and security

- Chat requests go directly from the Flutter client to the configured inference endpoint. For PocketLink Host, this is the active Host API connection; third-party providers use their own configured endpoints.
- Use loopback for an on-device provider where supported. Do not expose an unauthenticated inference API to the public internet.
- For a LAN provider, use a trusted private network and the provider's authentication controls.
- HTTPS is preferred for remote endpoints. Plain HTTP should be limited to trusted local development/network environments.
- This chat is a local model interface, not an MCP client. It does not execute PocketLink host actions, access files, or call tools. Use a separate MCP-capable client/model for MCP workflows.
- Local inference can consume substantial RAM, CPU and battery. On low-memory phones, use a small quantized model and close other heavy apps. PocketLink does not claim a model is suitable until the provider reports it loaded and responds successfully.

## Host-managed runtime

The Android Host plugin contains a pinned `llama.cpp` CMake dependency and JNI runtime for loading a GGUF model, formatting prompts with the model's embedded chat template, generating tokens, cancellation and unloading. The Host stores shared models in `Internal storage/PocketLink/AI Models`. Its authenticated model-management endpoints are `GET /api/ai/models`, `POST /api/ai/models/import`, `GET /api/ai/models/download?filename=...`, and HTTPS-only `POST /api/ai/models/download`. Imports are staged, checked for GGUF magic, and never overwrite an existing model; exports stream original bytes without moving the source file.

The Host Services screen provides model inventory, HTTPS URL downloads through the persistent Host download queue, Android document-picker import, Save As export, and load/unload controls. Before loading, PocketLink parses GGUF architecture and attention metadata, estimates the model file working set plus KV cache and runtime overhead, checks Android's available-memory and low-memory signals, and rejects loads that exceed 75% of currently available memory. This is a conservative estimate, not a guarantee against Android process termination. Current defaults are a 1024-token context and two CPU threads.

The Host also exposes authenticated OpenAI-compatible `GET /v1/models` and `POST /v1/chat/completions` endpoints, including SSE streaming and non-streaming text responses. The existing Host password can be supplied as the Client's Bearer API key. The Client can therefore connect directly to the Host without downloading the GGUF file or running inference locally. When opened from Explore, the Local AI screen automatically reuses the already-connected Host session. Third-party providers remain manually configurable. The native runtime is CPU-only; GPU acceleration and physical-device validation remain outstanding.
## Curated model catalogue

The Host Services > Local AI screen includes a small starter catalogue with direct Hugging Face GGUF downloads:

| Model | Quantization | Approximate file size | Intended use |
| --- | --- | ---: | --- |
| SmolLM2 360M Instruct | Q4_K_M | 271 MB | Smallest starter option |
| Qwen2.5 0.5B Instruct | Q4_K_M | 398 MB | Slightly larger general-purpose option |

The catalogue queues downloads through the existing authenticated Host download manager. Downloads use HTTPS and are saved to `Internal storage/PocketLink/AI Models`. They are not downloaded to the Client. The existing **Download URL** action remains available for other compatible GGUF files.

After the download finishes, refresh the model inventory, confirm that the file is marked GGUF verified, and tap its load action. The Host's memory preflight can reject a model when the current available-memory budget is insufficient. File size is not the same as runtime RAM use; keep additional memory available for the Android system and KV cache.

Model sources and file details:
- [SmolLM2 360M Instruct GGUF (Apache-2.0)](https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF), Q4_K_M file listed at approximately 0.271 GB.
- [Qwen2.5 0.5B Instruct GGUF](https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF), Q4_K_M file listed at approximately 398 MB; model card identifies Apache-2.0.

These are starter catalogue entries, not a claim that every device can load them. Successful inference still depends on available RAM, the Host build's llama.cpp support and physical-device validation.

## Implementation

The screen is implemented in `clients/flutter/lib/features/ai/local_ai_chat_screen.dart` and linked from the Explore grid in `clients/flutter/lib/features/home/explore_search_screens.dart`.

Developer credit: **augztn (aka nightx24)**.
