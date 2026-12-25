// SPDX-License-Identifier: GPL-3.0-only
import test from "node:test";
import assert from "node:assert/strict";
import { PocketLinkRelay, constantTimeEqual, readLimitedBody, sanitizeForwardedHeaders, verifyCloudflareAccessJwt } from "../src/index.js";
import { webcrypto } from "node:crypto";

test("tunnel secret comparison requires equal non-empty values", () => {
  assert.equal(constantTimeEqual("abc123", "abc123"), true);
  assert.equal(constantTimeEqual("abc123", "abc124"), false);
  assert.equal(constantTimeEqual("abc", "abcd"), false);
  assert.equal(constantTimeEqual("", ""), false);
});

test("forwarded request headers remove hop-by-hop and client-IP spoofing headers", () => {
  const source = new Headers({
    Authorization: "Basic dXNlcjpwYXNz",
    Range: "bytes=0-1023",
    Host: "attacker.example",
    Connection: "keep-alive, x-hop-private",
    "X-Forwarded-For": "203.0.113.1",
    "CF-Connecting-IP": "203.0.113.1",
    "X-PocketLink-Tunnel-Key": "do-not-forward",
    "Cf-Access-Jwt-Assertion": "sensitive-access-assertion",
    "Cf-Access-Authenticated-User-Email": "user@example.com",
    Cookie: "pocketlink_session=host-session; CF_Authorization=access-token; theme=dark",
    Origin: "https://attacker.example",
  });
  const result = sanitizeForwardedHeaders(source);
  assert.equal(result.get("authorization"), "Basic dXNlcjpwYXNz");
  assert.equal(result.get("range"), "bytes=0-1023");
  assert.equal(result.has("host"), false);
  assert.equal(result.has("connection"), false);
  assert.equal(result.has("x-hop-private"), false);
  assert.equal(result.has("x-forwarded-for"), false);
  assert.equal(result.has("cf-connecting-ip"), false);
  assert.equal(result.has("x-pocketlink-tunnel-key"), false);
  assert.equal(result.has("cf-access-jwt-assertion"), false);
  assert.equal(result.has("cf-access-authenticated-user-email"), false);
  assert.equal(result.get("cookie"), "pocketlink_session=host-session; theme=dark");
  assert.equal(result.has("origin"), false);
});

test("forwarded MCP requests retain paired-client and Streamable HTTP headers", () => {
  const source = new Headers({
    Authorization: "Bearer pocketlink-mcp-token",
    "Content-Type": "application/json",
    Accept: "application/json, text/event-stream",
    "MCP-Protocol-Version": "2025-06-18",
  });
  const result = sanitizeForwardedHeaders(source);
  assert.equal(result.get("authorization"), "Bearer pocketlink-mcp-token");
  assert.equal(result.get("content-type"), "application/json");
  assert.equal(result.get("accept"), "application/json, text/event-stream");
  assert.equal(result.get("mcp-protocol-version"), "2025-06-18");
  assert.equal(result.has("origin"), false);
});

test("request body reader enforces its cap while streaming", async () => {
  const request = new Request("https://relay.example/upload", {
    method: "POST",
    body: new Uint8Array([1, 2, 3, 4]),
  });
  assert.deepEqual([...await readLimitedBody(request, 4)], [1, 2, 3, 4]);

  const oversized = new Request("https://relay.example/upload", {
    method: "POST",
    body: new Uint8Array([1, 2, 3, 4, 5]),
  });
  await assert.rejects(readLimitedBody(oversized, 4), RangeError);
});

test("relay rejects unsupported methods and reports an offline host", async () => {
  const previousWebSocket = globalThis.WebSocket;
  const previousPair = globalThis.WebSocketRequestResponsePair;
  globalThis.WebSocket = { OPEN: 1 };
  globalThis.WebSocketRequestResponsePair = class {};
  try {
    const relay = new PocketLinkRelay({
      getWebSockets: () => [],
      setWebSocketAutoResponse: () => {},
    }, {});
    const anonymousApi = await relay.fetch(new Request("https://relay.example/api/files"));
    assert.equal(anonymousApi.status, 401);
    assert.equal(anonymousApi.headers.get("www-authenticate"), 'Basic realm="PocketLink"');

    // The browser login page must be able to read the configured username
    // before credentials are submitted. The native API still owns validation.
    const authConfig = await relay.fetch(new Request("https://relay.example/api/auth/config"));
    assert.equal(authConfig.status, 503);
    assert.match((await authConfig.json()).detail, /host is offline/);

    // Browser media elements cannot attach the JavaScript-held Basic header.
    // The HttpOnly browser session cookie must authenticate those subrequests.
    const cookieApi = await relay.fetch(new Request("https://relay.example/api/files/stream", {
      headers: { Cookie: "pocketlink_session=browser-session" },
    }));
    assert.equal(cookieApi.status, 503);
    assert.match((await cookieApi.json()).detail, /host is offline/);

    const offline = await relay.fetch(new Request("https://relay.example/"));
    assert.equal(offline.status, 503);
    assert.equal((await offline.json()).detail.includes("host is offline"), true);

    const unsupported = await relay.fetch({ url: "https://relay.example/", method: "TRACE" });
    assert.equal(unsupported.status, 405);
  } finally {
    if (previousWebSocket === undefined) delete globalThis.WebSocket;
    else globalThis.WebSocket = previousWebSocket;
    if (previousPair === undefined) delete globalThis.WebSocketRequestResponsePair;
    else globalThis.WebSocketRequestResponsePair = previousPair;
  }
});

test("response streaming waits for browser demand before sending each chunk", async () => {
  const previousWebSocket = globalThis.WebSocket;
  const previousPair = globalThis.WebSocketRequestResponsePair;
  globalThis.WebSocket = { OPEN: 1 };
  globalThis.WebSocketRequestResponsePair = class {};
  const sent = [];
  const socket = {
    readyState: 1,
    send(value) { sent.push(JSON.parse(value)); },
  };
  try {
    const relay = new PocketLinkRelay({
      getWebSockets: () => [],
      setWebSocketAutoResponse: () => {},
    }, {});
    relay.agent = socket;
    const responsePromise = relay.fetch(new Request("https://relay.example/health"));
    const requestFrame = sent.find((frame) => frame.type === "http_request");
    assert.ok(requestFrame);

    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_start",
      id: requestFrame.id,
      status: 200,
      headers: { "content-type": "text/plain" },
    }));
    const response = await responsePromise;
    const reader = response.body.getReader();
    const firstRead = reader.read();
    await Promise.resolve();
    assert.equal(sent.filter((frame) => frame.type === "http_response_credit").length, 1);

    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_chunk",
      id: requestFrame.id,
      data_b64: Buffer.from("ok").toString("base64"),
    }));
    const first = await firstRead;
    assert.equal(new TextDecoder().decode(first.value), "ok");

    const finalRead = reader.read();
    await Promise.resolve();
    assert.equal(sent.filter((frame) => frame.type === "http_response_credit").length, 2);
    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_end",
      id: requestFrame.id,
    }));
    assert.equal((await finalRead).done, true);
  } finally {
    if (previousWebSocket === undefined) delete globalThis.WebSocket;
    else globalThis.WebSocket = previousWebSocket;
    if (previousPair === undefined) delete globalThis.WebSocketRequestResponsePair;
    else globalThis.WebSocketRequestResponsePair = previousPair;
  }
});

test("early response end and error are retained before the stream is created", async () => {
  const previousWebSocket = globalThis.WebSocket;
  const previousPair = globalThis.WebSocketRequestResponsePair;
  globalThis.WebSocket = { OPEN: 1 };
  globalThis.WebSocketRequestResponsePair = class {};
  const sent = [];
  const socket = { readyState: 1, send(value) { sent.push(JSON.parse(value)); } };
  try {
    const relay = new PocketLinkRelay({
      getWebSockets: () => [],
      setWebSocketAutoResponse: () => {},
    }, {});
    relay.agent = socket;

    const emptyPromise = relay.fetch(new Request("https://relay.example/health"));
    const emptyId = sent.find((frame) => frame.type === "http_request").id;
    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_start", id: emptyId, status: 200, headers: {},
    }));
    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_end", id: emptyId,
    }));
    const empty = await emptyPromise;
    assert.equal(empty.status, 200);
    assert.equal(empty.body, null);

    const failedPromise = relay.fetch(new Request("https://relay.example/health"));
    const failedId = sent.filter((frame) => frame.type === "http_request").at(-1).id;
    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_start", id: failedId, status: 200, headers: {},
    }));
    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_error", id: failedId, message: "Local stream failed.",
    }));
    const failed = await failedPromise;
    assert.equal(failed.status, 502);
    assert.match((await failed.json()).detail, /Local stream failed/);
  } finally {
    if (previousWebSocket === undefined) delete globalThis.WebSocket;
    else globalThis.WebSocket = previousWebSocket;
    if (previousPair === undefined) delete globalThis.WebSocketRequestResponsePair;
    else globalThis.WebSocketRequestResponsePair = previousPair;
  }
});


test("authenticated WebDAV PROPFIND requests pass through the permanent relay", async () => {
  const previousWebSocket = globalThis.WebSocket;
  const previousPair = globalThis.WebSocketRequestResponsePair;
  globalThis.WebSocket = { OPEN: 1 };
  globalThis.WebSocketRequestResponsePair = class {};
  const sent = [];
  const socket = { readyState: 1, send(value) { sent.push(JSON.parse(value)); } };
  try {
    const relay = new PocketLinkRelay({
      getWebSockets: () => [],
      setWebSocketAutoResponse: () => {},
    }, {});
    relay.agent = socket;
    const propfindRequest = new Request("https://relay.example/dav/", {
      method: "POST",
      headers: {
        Authorization: "Basic dXNlcjpwYXNz",
        Depth: "1",
        "Content-Type": "application/xml; charset=utf-8",
      },
      body: '<?xml version="1.0"?><D:propfind xmlns:D="DAV:"><D:allprop/></D:propfind>',
    });
    Object.defineProperty(propfindRequest, "method", { value: "PROPFIND" });
    const responsePromise = relay.fetch(propfindRequest);
    await new Promise((resolve) => setImmediate(resolve));
    const frame = sent.find((item) => item.type === "http_request");
    assert.ok(frame);
    assert.equal(frame.method, "PROPFIND");
    assert.equal(frame.path, "/dav/");
    assert.equal(frame.headers.authorization, "Basic dXNlcjpwYXNz");
    assert.equal(frame.headers.depth, "1");
    assert.ok(frame.body_b64.length > 0);

    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_start",
      id: frame.id,
      status: 207,
      headers: { "content-type": "application/xml; charset=utf-8", "dav": "1" },
    }));
    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_end",
      id: frame.id,
    }));
    const response = await responsePromise;
    assert.equal(response.status, 207);
    assert.equal(response.headers.get("dav"), "1");
  } finally {
    if (previousWebSocket === undefined) delete globalThis.WebSocket;
    else globalThis.WebSocket = previousWebSocket;
    if (previousPair === undefined) delete globalThis.WebSocketRequestResponsePair;
    else globalThis.WebSocketRequestResponsePair = previousPair;
  }
});


test("authenticated SAF-volume WebDAV PROPFIND preserves the volume route through the permanent relay", async () => {
  const previousWebSocket = globalThis.WebSocket;
  const previousPair = globalThis.WebSocketRequestResponsePair;
  globalThis.WebSocket = { OPEN: 1 };
  globalThis.WebSocketRequestResponsePair = class {};
  const sent = [];
  const socket = { readyState: 1, send(value) { sent.push(JSON.parse(value)); } };
  try {
    const relay = new PocketLinkRelay({
      getWebSockets: () => [],
      setWebSocketAutoResponse: () => {},
    }, {});
    relay.agent = socket;
    const volumeId = "usb-volume-123";
    const volumePath = `/dav-volumes/${volumeId}/Music/`;
    const propfindRequest = new Request(`https://relay.example${volumePath}`, {
      method: "POST",
      headers: {
        Authorization: "Basic dXNlcjpwYXNz",
        Depth: "1",
        "Content-Type": "application/xml; charset=utf-8",
      },
      body: '<?xml version="1.0"?><D:propfind xmlns:D="DAV:"><D:allprop/></D:propfind>',
    });
    Object.defineProperty(propfindRequest, "method", { value: "PROPFIND" });
    const responsePromise = relay.fetch(propfindRequest);
    await new Promise((resolve) => setImmediate(resolve));
    const frame = sent.find((item) => item.type === "http_request");
    assert.ok(frame);
    assert.equal(frame.method, "PROPFIND");
    assert.equal(frame.path, volumePath);
    assert.equal(frame.headers.authorization, "Basic dXNlcjpwYXNz");
    assert.equal(frame.headers.depth, "1");
    assert.ok(frame.body_b64.length > 0);

    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_start",
      id: frame.id,
      status: 207,
      headers: { "content-type": "application/xml; charset=utf-8", "dav": "1" },
    }));
    relay.handleHostMessage(socket, JSON.stringify({
      type: "http_response_end",
      id: frame.id,
    }));
    const response = await responsePromise;
    assert.equal(response.status, 207);
    assert.equal(response.headers.get("dav"), "1");
  } finally {
    if (previousWebSocket === undefined) delete globalThis.WebSocket;
    else globalThis.WebSocket = previousWebSocket;
    if (previousPair === undefined) delete globalThis.WebSocketRequestResponsePair;
    else globalThis.WebSocketRequestResponsePair = previousPair;
  }
});


test("relay rejects cross-origin and opaque browser origins before forwarding", async () => {
  const previousWebSocket = globalThis.WebSocket;
  const previousPair = globalThis.WebSocketRequestResponsePair;
  globalThis.WebSocket = { OPEN: 1 };
  globalThis.WebSocketRequestResponsePair = class {};
  try {
    const relay = new PocketLinkRelay({
      getWebSockets: () => [],
      setWebSocketAutoResponse: () => {},
    }, {});

    const crossOrigin = await relay.fetch(new Request("https://relay.example/api/files", {
      method: "POST",
      headers: {
        Origin: "https://attacker.example",
        Authorization: "Basic dXNlcjpwYXNz",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ path: "sensitive" }),
    }));
    assert.equal(crossOrigin.status, 403);
    assert.match((await crossOrigin.json()).detail, /Cross-origin/);

    const opaqueOrigin = await relay.fetch(new Request("https://relay.example/api/files", {
      method: "POST",
      headers: {
        Origin: "null",
        Authorization: "Basic dXNlcjpwYXNz",
        "Content-Type": "application/json",
      },
      body: "{}",
    }));
    assert.equal(opaqueOrigin.status, 403);

    const sameOrigin = await relay.fetch(new Request("https://relay.example/health", {
      headers: { Origin: "https://relay.example" },
    }));
    assert.equal(sameOrigin.status, 503);
    assert.match((await sameOrigin.json()).detail, /host is offline/);

    const nonBrowserClient = await relay.fetch(new Request("https://relay.example/health"));
    assert.equal(nonBrowserClient.status, 503);
  } finally {
    if (previousWebSocket === undefined) delete globalThis.WebSocket;
    else globalThis.WebSocket = previousWebSocket;
    if (previousPair === undefined) delete globalThis.WebSocketRequestResponsePair;
    else globalThis.WebSocketRequestResponsePair = previousPair;
  }
});


test("browser hostname requires Cloudflare Access while native API hostname remains compatible", async () => {
  const previousWebSocket = globalThis.WebSocket;
  const previousPair = globalThis.WebSocketRequestResponsePair;
  globalThis.WebSocket = { OPEN: 1 };
  globalThis.WebSocketRequestResponsePair = class {};
  try {
    const relay = new PocketLinkRelay(
      { getWebSockets: () => [], setWebSocketAutoResponse: () => {} },
      {
        ACCESS_HOSTNAME: "browser.example",
        CF_ACCESS_TEAM_DOMAIN: "team.cloudflareaccess.com",
        CF_ACCESS_AUD: "pocketlink-browser-audience",
      },
    );
    const denied = await relay.fetch(new Request("https://browser.example/", {
      headers: { "Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "navigate" },
    }));
    assert.equal(denied.status, 401);
    assert.match((await denied.json()).detail, /Cloudflare Access session/);

    const native = await relay.fetch(new Request("https://api.example/health"));
    assert.equal(native.status, 503);
    assert.match((await native.json()).detail, /host is offline/);
  } finally {
    if (previousWebSocket === undefined) delete globalThis.WebSocket;
    else globalThis.WebSocket = previousWebSocket;
    if (previousPair === undefined) delete globalThis.WebSocketRequestResponsePair;
    else globalThis.WebSocketRequestResponsePair = previousPair;
  }
});

test("Cloudflare Access JWT verifier checks signature, issuer, audience and expiry", async () => {
  const pair = await webcrypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
    true,
    ["sign", "verify"],
  );
  const jwk = await webcrypto.subtle.exportKey("jwk", pair.publicKey);
  jwk.kid = "access-test-key";
  jwk.use = "sig";
  const previousFetch = globalThis.fetch;
  globalThis.fetch = async () => new Response(JSON.stringify({ keys: [jwk] }), {
    status: 200,
    headers: { "content-type": "application/json" },
  });
  try {
    const env = {
      CF_ACCESS_TEAM_DOMAIN: "team.cloudflareaccess.com",
      CF_ACCESS_AUD: "pocketlink-browser-audience",
    };
    const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
    const header = encode({ alg: "RS256", kid: "access-test-key", typ: "JWT" });
    const claims = encode({
      iss: "https://team.cloudflareaccess.com",
      aud: ["pocketlink-browser-audience"],
      exp: Math.floor(Date.now() / 1000) + 300,
      nbf: Math.floor(Date.now() / 1000) - 5,
    });
    const signingInput = header + "." + claims;
    const signature = await webcrypto.subtle.sign(
      "RSASSA-PKCS1-v1_5",
      pair.privateKey,
      new TextEncoder().encode(signingInput),
    );
    const token = signingInput + "." + Buffer.from(signature).toString("base64url");
    assert.equal(await verifyCloudflareAccessJwt(token, env), true);
    assert.equal(await verifyCloudflareAccessJwt(token, { ...env, CF_ACCESS_AUD: "wrong-audience" }), false);
    assert.equal(await verifyCloudflareAccessJwt(token + "x", env), false);
  } finally {
    globalThis.fetch = previousFetch;
  }
});
