// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Augztn
//
// PocketLink Cloudflare Worker + Durable Object relay.
// The host opens an authenticated outbound WebSocket; public HTTPS requests
// are forwarded only to that connected host's loopback PocketLink API.

const TUNNEL_PATH = "/__pocketlink_tunnel";
const MAX_REQUEST_BODY_BYTES = 4 * 1024 * 1024;
const MAX_PENDING_REQUESTS = 8;
const REQUEST_TIMEOUT_MS = 60_000;
const RESPONSE_CHUNK_BYTES = 48 * 1024;
const ALLOWED_METHODS = new Set(["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "PROPFIND"]);
const HOP_BY_HOP_HEADERS = new Set([
  "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
  "te", "trailer", "transfer-encoding", "upgrade", "host",
  "cf-connecting-ip", "x-forwarded-for", "x-real-ip", "true-client-ip", "origin",
  "x-pocketlink-tunnel-key",
]);


const ACCESS_CERTS_TTL_MS = 5 * 60 * 1000;
let accessCertsCache = { expiresAt: 0, keys: [] };

function decodeBase64Url(value) {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized.padEnd(Math.ceil(normalized.length / 4) * 4, "=");
  const binary = atob(padded);
  return Uint8Array.from(binary, (character) => character.charCodeAt(0));
}

function isAccessBrowserRequest(request, accessHostname) {
  const url = new URL(request.url);
  if (url.hostname.toLowerCase() !== accessHostname.toLowerCase()) return false;
  return request.headers.has("sec-fetch-site") ||
    request.headers.has("sec-fetch-mode") ||
    request.headers.has("origin") ||
    request.headers.has("cf-access-jwt-assertion") ||
    /(?:^|;\s*)CF_Authorization=/.test(request.headers.get("cookie") || "");
}

async function getAccessSigningKeys(teamDomain) {
  if (accessCertsCache.expiresAt > Date.now() && accessCertsCache.keys.length) return accessCertsCache.keys;
  const domain = teamDomain.replace(/^https?:\/\//i, "").replace(/\/$/, "");
  if (!/^[a-z0-9.-]+$/i.test(domain)) throw new Error("Invalid Cloudflare Access team domain.");
  const response = await fetch("https://" + domain + "/cdn-cgi/access/certs", { headers: { Accept: "application/json" } });
  if (!response.ok) throw new Error("Cloudflare Access signing keys are unavailable.");
  const payload = await response.json();
  if (!Array.isArray(payload.keys) || payload.keys.length === 0) throw new Error("Cloudflare Access returned no signing keys.");
  accessCertsCache = { expiresAt: Date.now() + ACCESS_CERTS_TTL_MS, keys: payload.keys };
  return accessCertsCache.keys;
}

export async function verifyCloudflareAccessJwt(token, env) {
  if (typeof token !== "string" || token.length > 16_384) return false;
  const teamDomain = String(env.CF_ACCESS_TEAM_DOMAIN || "").trim();
  const audience = String(env.CF_ACCESS_AUD || "").trim();
  if (!teamDomain || !audience) return false;
  const parts = token.split(".");
  if (parts.length !== 3 || parts.some((part) => !part)) return false;
  try {
    const header = JSON.parse(new TextDecoder().decode(decodeBase64Url(parts[0])));
    const claims = JSON.parse(new TextDecoder().decode(decodeBase64Url(parts[1])));
    if (header.alg !== "RS256" || typeof header.kid !== "string") return false;
    const domain = teamDomain.replace(/^https?:\/\//i, "").replace(/\/$/, "");
    const issuer = "https://" + domain;
    const now = Math.floor(Date.now() / 1000);
    const audiences = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (claims.iss !== issuer || !audiences.includes(audience) ||
        !Number.isFinite(claims.exp) || claims.exp <= now ||
        (claims.nbf != null && (!Number.isFinite(claims.nbf) || claims.nbf > now + 60))) return false;
    const jwk = (await getAccessSigningKeys(domain)).find((key) => key.kid === header.kid && key.kty === "RSA" && key.use === "sig");
    if (!jwk) return false;
    const publicKey = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
    return await crypto.subtle.verify("RSASSA-PKCS1-v1_5", publicKey, decodeBase64Url(parts[2]), new TextEncoder().encode(parts[0] + "." + parts[1]));
  } catch (_) { return false; }
}

function hasCrossOriginRequest(request, requestUrl) {
  const origin = request.headers?.get?.("origin") ?? null;
  if (origin === null) return false;
  try {
    return new URL(origin).origin !== requestUrl.origin;
  } catch (_) {
    // Treat opaque, malformed, and "null" origins as untrusted browser origins.
    return true;
  }
}

function jsonError(status, detail) {
  return new Response(JSON.stringify({ detail }), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

export function sanitizeForwardedHeaders(input) {
  const blocked = new Set([
    ...HOP_BY_HOP_HEADERS,
    "cf-access-jwt-assertion",
    "cf-access-authenticated-user-email",
  ]);
  for (const name of (input.get("connection") || "").split(",")) {
    const token = name.trim().toLowerCase();
    if (token) blocked.add(token);
  }
  const headers = new Headers();
  for (const [name, value] of input.entries()) {
    const normalizedName = name.toLowerCase();
    if (blocked.has(normalizedName)) continue;
    if (normalizedName === "cookie") {
      const safeCookies = value.split(";")
        .map((cookie) => cookie.trim())
        .filter((cookie) => cookie && !/^CF_Authorization=/i.test(cookie));
      if (safeCookies.length) headers.append(name, safeCookies.join("; "));
      continue;
    }
    headers.append(name, value);
  }
  return headers;
}

export function constantTimeEqual(left, right) {
  if (typeof left !== "string" || typeof right !== "string" || left.length === 0 || left.length !== right.length) {
    return false;
  }
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) {
    diff |= left.charCodeAt(i) ^ right.charCodeAt(i);
  }
  return diff === 0;
}


export async function readLimitedBody(request, limit = MAX_REQUEST_BODY_BYTES) {
  if (!request.body) return new Uint8Array(0);
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > limit) {
        await reader.cancel("Request body limit exceeded.");
        throw new RangeError("Request body exceeds the relay limit.");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const result = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    result.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return result;
}

function bytesToBase64(bytes) {
  let binary = "";
  for (let offset = 0; offset < bytes.length; offset += 0x8000) {
    binary += String.fromCharCode(...bytes.subarray(offset, offset + 0x8000));
  }
  return btoa(binary);
}

function base64ToBytes(encoded) {
  const binary = atob(encoded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

export default {
  async fetch(request, env) {
    const id = env.POCKETLINK_RELAY.idFromName("primary");
    return env.POCKETLINK_RELAY.get(id).fetch(request);
  },
};

export class PocketLinkRelay {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.pending = new Map();
    this.incoming = 0;
    const sessions = this.state.getWebSockets()
      .map((socket) => ({ socket, attachment: socket.deserializeAttachment() }))
      .filter((item) => item.attachment?.role === "host" && item.socket.readyState === WebSocket.OPEN)
      .sort((a, b) => (b.attachment.connectedAt || 0) - (a.attachment.connectedAt || 0));
    this.agent = sessions[0]?.socket || null;
    this.state.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  async fetch(request) {
    const url = new URL(request.url);
    const accessHostname = String(this.env.ACCESS_HOSTNAME || "").trim();
    const accessTeamDomain = String(this.env.CF_ACCESS_TEAM_DOMAIN || "").trim();
    const accessAudience = String(this.env.CF_ACCESS_AUD || "").trim();
    if (accessHostname && isAccessBrowserRequest(request, accessHostname)) {
      if (!accessTeamDomain || !accessAudience) {
        return jsonError(503, "Cloudflare Access is enabled for this hostname but its team domain or audience is not configured.");
      }
      const assertion = request.headers.get("cf-access-jwt-assertion") || "";
      if (!await verifyCloudflareAccessJwt(assertion, this.env)) {
        return jsonError(401, "A valid Cloudflare Access session is required.");
      }
    }
    // Browser cookies and cached Basic credentials must not authorize cross-site mutations.
    if (hasCrossOriginRequest(request, url)) {
      return jsonError(403, "Cross-origin requests are not allowed.");
    }
    if (url.pathname === TUNNEL_PATH) return this.acceptHost(request);

    if (!ALLOWED_METHODS.has(request.method)) {
      return jsonError(405, "Method not supported by PocketLink relay.");
    }
    const publicShell = request.method === "GET" &&
      (url.pathname === "/" || url.pathname === "/login" || url.pathname === "/health" ||
        url.pathname === "/api/auth/config");
    // Reject anonymous API requests before buffering or relaying their bodies.
    // The Android API still verifies the actual Basic credentials.
    if (!publicShell && !request.headers.has("authorization") && !request.headers.has("cookie")) {
      const unauthorized = jsonError(401, "PocketLink credentials are required.");
      unauthorized.headers.set("www-authenticate", 'Basic realm="PocketLink"');
      return unauthorized;
    }
    const agent = this.agent;
    if (!agent || agent.readyState !== WebSocket.OPEN) {
      return jsonError(503, "PocketLink host is offline. Start the host tunnel and retry.");
    }
    if (this.pending.size + this.incoming >= MAX_PENDING_REQUESTS) {
      return jsonError(503, "PocketLink relay is busy. Retry shortly.");
    }

    // Reserve capacity before reading the body so concurrent uploads cannot
    // exceed the bounded number of in-flight relay requests.
    this.incoming += 1;
    let body = new Uint8Array(0);
    let id;
    let headers;
    let controllerRef;
    let resolved = false;
    let timer;
    let resolveResponse;
    let responsePromise;
    let pendingEntry;
    try {
      const declaredLength = Number(request.headers.get("content-length") || 0);
      if (declaredLength > MAX_REQUEST_BODY_BYTES) {
        return jsonError(413, "Request body exceeds the current 4 MiB relay limit.");
      }
      if (request.method !== "GET" && request.method !== "HEAD") {
        body = await readLimitedBody(request);
      }

      id = crypto.randomUUID();
      headers = sanitizeForwardedHeaders(request.headers);
      controllerRef = { current: null };
      responsePromise = new Promise((resolve) => { resolveResponse = resolve; });
      this.pending.set(id, {
        resolve: resolveResponse,
        getController: () => controllerRef.current,
        get resolved() { return resolved; },
        set resolved(value) { resolved = value; },
        creditOutstanding: false,
        ended: false,
        error: null,
        timer: null,
      });
      pendingEntry = this.pending.get(id);
      this.refreshPendingTimeout(id);
      timer = pendingEntry.timer;
    } catch (error) {
      if (id) {
        const entry = this.pending.get(id);
        if (entry) {
          clearTimeout(entry.timer);
          this.pending.delete(id);
        }
      }
      if (error instanceof RangeError) return jsonError(413, "Request body exceeds the current 4 MiB relay limit.");
      return jsonError(400, "Could not prepare the request for the PocketLink host.");
    } finally {
      this.incoming -= 1;
    }

    const frame = {
      type: "http_request",
      id,
      method: request.method,
      path: url.pathname + url.search,
      headers: Object.fromEntries(headers.entries()),
      body_b64: body.byteLength ? bytesToBase64(body) : "",
    };

    try {
      agent.send(JSON.stringify(frame));
    } catch (_) {
      clearTimeout(timer);
      this.pending.delete(id);
      return jsonError(502, "Could not forward the request to the PocketLink host.");
    }

    const response = await responsePromise;
    if (response instanceof Response) return response;
    if (pendingEntry?.error) return jsonError(502, pendingEntry.error);
    if (pendingEntry?.ended || request.method === "HEAD" || [204, 205, 304].includes(response.status)) {
      return new Response(null, { status: response.status, headers: response.headers });
    }

    // Pull-driven response streaming: the host sends one chunk only after the
    // browser consumes the previous chunk, bounding relay memory for large files.
    const readable = new ReadableStream({
      start(controller) { controllerRef.current = controller; },
      pull: () => {
        const entry = this.pending.get(id);
        if (!entry || !entry.resolved || entry.creditOutstanding) return;
        entry.creditOutstanding = true;
        try {
          agent.send(JSON.stringify({ type: "http_response_credit", id }));
        } catch (_) {
          clearTimeout(entry.timer);
          this.pending.delete(id);
          try { entry.getController()?.error(new Error("Could not request the next host response chunk.")); } catch (_) {}
        }
      },
      cancel: () => {
        const entry = this.pending.get(id);
        if (entry) {
          clearTimeout(entry.timer);
          this.pending.delete(id);
          try { agent.send(JSON.stringify({ type: "http_request_cancel", id })); } catch (_) {}
        }
      },
    });
    return new Response(readable, { status: response.status, headers: response.headers });
  }

  acceptHost(request) {
    const expected = this.env.TUNNEL_SECRET || "";
    const provided = request.headers.get("X-PocketLink-Tunnel-Key") || "";
    if (expected.length < 32 || !constantTimeEqual(provided, expected)) {
      return jsonError(401, "Invalid PocketLink tunnel secret.");
    }
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return jsonError(426, "WebSocket upgrade required.");
    }

    const pair = new WebSocketPair();
    const client = pair[0];
    const server = pair[1];

    const previous = this.agent;
    if (previous && previous.readyState === WebSocket.OPEN) {
      this.failPending("PocketLink host tunnel was replaced.");
      try { previous.close(1012, "Replaced by a new host connection."); } catch (_) {}
    }
    server.serializeAttachment({ role: "host", connectedAt: Date.now() });
    this.state.acceptWebSocket(server);
    this.agent = server;
    return new Response(null, { status: 101, webSocket: client });
  }

  webSocketMessage(socket, message) {
    this.handleHostMessage(socket, message);
  }

  webSocketClose(socket, code, reason) {
    this.handleHostClose(socket);
    if (code >= 1000 && code < 5000 && ![1004, 1005, 1006, 1015].includes(code)) {
      try { socket.close(code, reason); } catch (_) {}
    } else {
      try { socket.close(); } catch (_) {}
    }
  }

  webSocketError(socket) {
    this.handleHostClose(socket);
  }

  failPending(message) {
    for (const [id, entry] of this.pending) {
      clearTimeout(entry.timer);
      if (!entry.resolved) {
        entry.resolve(jsonError(502, message));
      } else if (entry.getController()) {
        try { entry.getController().error(new Error(message)); } catch (_) {}
      } else {
        entry.error = message;
      }
      this.pending.delete(id);
    }
  }

  handleHostClose(socket) {
    if (this.agent !== socket) return;
    this.agent = null;
    this.failPending("PocketLink host tunnel disconnected.");
  }

  refreshPendingTimeout(id) {
    const entry = this.pending.get(id);
    if (!entry) return;
    clearTimeout(entry.timer);
    entry.timer = setTimeout(() => {
      const current = this.pending.get(id);
      if (!current) return;
      this.pending.delete(id);
      try { this.agent?.send(JSON.stringify({ type: "http_request_cancel", id })); } catch (_) {}
      if (!current.resolved) {
        current.resolve(jsonError(504, "PocketLink host request timed out."));
      } else if (current.getController()) {
        try { current.getController().error(new Error("PocketLink host request timed out.")); } catch (_) {}
      } else {
        current.error = "PocketLink host request timed out.";
      }
    }, REQUEST_TIMEOUT_MS);
  }

  handleHostMessage(socket, raw) {
    if (socket !== this.agent || typeof raw !== "string" || raw.length > 96 * 1024) return;
    if (raw === "pong") return;
    let message;
    try { message = JSON.parse(raw); } catch (_) { return; }
    const id = typeof message.id === "string" ? message.id : "";
    const entry = this.pending.get(id);
    if (!entry) return;

    if (message.type === "http_response_start") {
      const status = Number(message.status);
      if (!Number.isInteger(status) || status < 100 || status > 599 || entry.resolved) return;
      const headers = new Headers();
      if (message.headers && typeof message.headers === "object") {
        for (const [name, value] of Object.entries(message.headers)) {
          if (HOP_BY_HOP_HEADERS.has(name.toLowerCase())) continue;
          if (typeof value === "string") {
            try { headers.append(name, value); } catch (_) {}
          }
        }
      }
      this.refreshPendingTimeout(id);
      entry.resolved = true;
      entry.resolve({ status, headers });
      return;
    }

    if (message.type === "http_response_chunk") {
      if (!entry.resolved || !entry.creditOutstanding || typeof message.data_b64 !== "string") return;
      try {
        const bytes = base64ToBytes(message.data_b64);
        if (bytes.byteLength === 0 || bytes.byteLength > RESPONSE_CHUNK_BYTES) {
          throw new Error("Invalid response frame size");
        }
        entry.creditOutstanding = false;
        entry.getController()?.enqueue(bytes);
        this.refreshPendingTimeout(id);
      } catch (_) {
        clearTimeout(entry.timer);
        this.pending.delete(id);
        try { this.agent?.send(JSON.stringify({ type: "http_request_cancel", id })); } catch (_) {}
        try { entry.getController()?.error(new Error("Invalid response chunk from host.")); } catch (_) {}
      }
      return;
    }

    if (message.type === "http_response_end") {
      clearTimeout(entry.timer);
      entry.ended = true;
      this.pending.delete(id);
      try { entry.getController()?.close(); } catch (_) {}
      return;
    }

    if (message.type === "http_response_error") {
      clearTimeout(entry.timer);
      this.pending.delete(id);
      const detail = typeof message.message === "string" ? message.message.slice(0, 500) : "Host proxy failed.";
      if (!entry.resolved) {
        entry.resolve(jsonError(502, detail));
      } else if (entry.getController()) {
        try { entry.getController().error(new Error(detail)); } catch (_) {}
      } else {
        entry.error = detail;
      }
    }
  }
}
