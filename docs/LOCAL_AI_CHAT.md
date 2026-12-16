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
5. From the Flutter Client, open Explore → Local AI. Use **Manage Host models** in the app bar to open the Host model manager remotely. It shows the curated downloadable catalogue, installed GGUF inventory, runtime status, and Host download jobs. From the browser Client, open Local AI and use **Host model management** to access the same curated catalogue and installed inventory, queue HTTPS downloads, import a GGUF from the browser device, configure runtime settings, load/unload a model, monitor Host download progress, and export a model.
6. Start chatting from either Client. Both interfaces use the same Host inventory and runtime; GGUF files remain on the Host and inference runs on the Host. The browser export action is an explicit copy to the browser's download location.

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
- The current Local AI chat accepts text prompts only. Photo/video understanding, PDF/ZIP ingestion, general file attachments and AI file editing are not implemented yet. Do not send file bytes as if the current text-only llama.cpp runtime can interpret them; a secure extraction and multimodal/OCR pipeline is required.
- Local inference can consume substantial RAM, CPU and battery. On low-memory phones, use a small quantized model and close other heavy apps. PocketLink does not claim a model is suitable until the provider reports it loaded and responds successfully.

## Host-managed runtime

The Android Host plugin contains a pinned `llama.cpp` CMake dependency and JNI runtime for loading a GGUF model, formatting prompts with the model's embedded chat template, generating tokens, cancellation and unloading. The Host stores shared models in `Internal storage/PocketLink/AI Models`. Its authenticated model-management endpoints are `GET /api/ai/models`, `POST /api/ai/models/import`, `DELETE /api/ai/models?filename=...`, `GET /api/ai/models/download?filename=...`, and HTTPS-only `POST /api/ai/models/download`. Model deletion validates a single `.gguf` filename, stays inside the Host model directory, and refuses to delete the model currently loaded in the runtime or any model while the runtime is loading or unloading. The runtime-state check and file deletion share the same lifecycle lock as load/unload transitions, preventing a load from starting between the check and deletion. The runtime publishes `loading` before GGUF inspection begins, so deletion is blocked throughout the full load preparation and native-load lifecycle; overlapping load/unload requests are rejected or cancelled without replacing the pending lifecycle state. Imports are staged, checked for GGUF magic, and never overwrite an existing model; exports stream original bytes without moving the source file.

The Host Services screen and both Client interfaces provide access to the same Host model inventory and runtime. The Flutter Client uses the Host model manager screen; the browser Client uses the Local AI model-management panel. They share HTTPS URL downloads through the persistent Host download queue, GGUF import, export, and load/unload controls. Browser imports upload the selected GGUF to the Host; browser exports stream the original model file to the browser's download location. The Local AI model catalogue polls the existing Host download jobs and shows each matching GGUF download's queue state, live progress bar, percentage and transferred/total size; failed jobs can be retried from the model card. Before loading, PocketLink parses GGUF architecture and attention metadata, estimates the model file working set plus KV cache and runtime overhead, checks Android's available-memory and low-memory signals, and rejects loads that exceed 75% of currently available memory. This is a conservative estimate, not a guarantee against Android process termination. Current defaults are a 1024-token context and two CPU threads.

The Host exposes two distinct model-list contracts. Authenticated `GET /api/ai/models` returns the stored GGUF inventory, including models that are not loaded. Authenticated OpenAI-compatible `GET /v1/models` returns only models currently available to the inference runtime; it is intentionally empty when no model is loaded. Clients use the inventory endpoint for model management and the OpenAI endpoint to determine whether chat is ready. The Host also exposes `POST /v1/chat/completions`, including SSE streaming and non-streaming text responses. Inference is single-flight: while one generation is active, additional chat requests are rejected with HTTP 409 Conflict rather than queued. Retry after the active response completes. This bounds queued inference work because llama.cpp runs one generation session at a time. The existing Host password can be supplied as the Client's Bearer API key. The Client can therefore connect directly to the Host without downloading the GGUF file or running inference locally. When the runtime is unloaded, the Flutter chat screen reports how many verified models are stored and directs the user to **Manage Host models** rather than treating an empty runtime list as an empty inventory. When opened from Explore, the Local AI screen automatically reuses the already-connected Host session. Third-party providers remain manually configurable. The native runtime is CPU-only; GPU acceleration and physical-device validation remain outstanding.
## Curated model catalogue

The Host Services > Local AI screen provides a curated catalogue of standard and uncensored GGUF options. The list includes the Android-sized selections from the [USB-Uncensored-LLM model configuration](https://github.com/techjarves/USB-Uncensored-LLM/blob/main/Shared/config/models.json), plus smaller standard starter models:

| Model | Type | Quantization | Approximate file size | RAM guidance |
| --- | --- | --- | ---: | --- |
| SmolLM2 360M Instruct | Standard | Q4_K_M | 271 MB | 2 GB+ device RAM; runtime check required |
| Qwen2.5 0.5B Instruct | Standard | Q4_K_M | 398 MB | 2 GB+ device RAM; runtime check required |
| SmolLM2 1.7B Uncensored | Uncensored | Q4_K_M | 1.11 GB | 4 GB+ recommended |
| Qwen2.5 1.5B Instruct | Standard | Q4_K_M | 986 MB | 4 GB+ recommended |
| Gemma 2 2B Abliterated | Uncensored | Q4_K_M | 1.71 GB | 4 GB+ recommended |
| Phi-3.5 Mini 3.8B | Standard | Q4_K_M | 2.2 GB | Minimum 4 GB device RAM |

The same curated catalogue is shown in the Flutter Host Model Manager and the browser Client's Host model management panel. Both Clients queue downloads through the existing authenticated Host download API. Downloads use HTTPS and are saved to `Internal storage/PocketLink/AI Models`; the Client only sends the request and displays Host-reported job progress. They are not downloaded to the Client. The existing **Download URL** action remains available for other compatible GGUF files. A catalogue checkmark means a matching file already exists in the Host inventory and the Host verified its GGUF magic; it does not mean this Client downloaded it. Imported files also count as available on the Host. Invalid or incomplete matching files must not be shown as installed. The Flutter Host Model Manager groups duplicate download suffixes such as `model (1).gguf` under one model family while retaining each file as a separate item. Each file has explicit Load, Export and Delete actions; Delete requires confirmation and cannot remove the currently loaded model. File sizes use human-readable units, loaded state is shown on the matching file, and the detail route hides the persistent dashboard dock. Its header uses the shared feathered glass treatment.

RAM guidance is a conservative device-level recommendation, not a guaranteed load result. The Host's live memory preflight remains authoritative and can reject a model when available memory is insufficient. File size is not runtime RAM use: inference also needs memory for model tensors, context/KV cache, native runtime overhead and Android itself. A phone with 4 GB total RAM may still fail to load Phi-3.5 if too little memory is free.

After a download finishes, refresh the model inventory, confirm that the file is marked GGUF verified, and tap its load action. Only one model is loaded in the Host runtime at a time.

Model sources:
- [SmolLM2 360M Instruct GGUF](https://huggingface.co/bartowski/SmolLM2-360M-Instruct-GGUF)
- [Qwen2.5 0.5B Instruct GGUF](https://huggingface.co/bartowski/Qwen2.5-0.5B-Instruct-GGUF)
- [SmolLM2 1.7B Uncensored GGUF](https://huggingface.co/mradermacher/SmolLM2-1.7B-Instruct-Uncensored-GGUF)
- [Qwen2.5 1.5B Instruct GGUF](https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF)
- [Gemma 2 2B Abliterated GGUF](https://huggingface.co/bartowski/gemma-2-2b-it-abliterated-GGUF)
- [Phi-3.5 Mini 3.8B GGUF](https://huggingface.co/bartowski/Phi-3.5-mini-instruct-GGUF)

The uncensored/abliterated label describes the upstream fine-tune, not a PocketLink promise that the model will answer every request. Model behavior remains dependent on the weights and prompt template. Successful inference still depends on available RAM, llama.cpp compatibility and physical-device validation.

### GGUF import safety

Host imports first copy the uploaded file into a uniquely named staging file inside `PocketLink/AI Models`, verify the GGUF magic, and then move the staged file into its final name without a replace-existing option. If another import or external file operation creates the same destination concurrently, the second import fails as a duplicate instead of replacing the first model. Temporary staging files are cleaned up on failure. The original uploaded source remains owned by the request handler and is cleaned up there.

## Implementation

The screen is implemented in `clients/flutter/lib/features/ai/local_ai_chat_screen.dart` and linked from the Explore grid in `clients/flutter/lib/features/home/explore_search_screens.dart`.

Developer credit: **augztn (aka nightx24)**.
