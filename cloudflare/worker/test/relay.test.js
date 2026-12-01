// SPDX-License-Identifier: GPL-3.0-only
import test from "node:test";
import assert from "node:assert/strict";
import { PocketLinkRelay, constantTimeEqual, readLimitedBody, sanitizeForwardedHeaders } from "../src/index.js";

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
