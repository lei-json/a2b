import assert from "node:assert/strict";
import { test } from "node:test";
import { handlePreference, ProviderRouter } from "./worker.mjs";

const preference = {
  preset: "stay_indoors",
  max_extra_minutes: null,
  outdoor_tolerance: null,
  fewer_floor_changes: null,
  off_topic: false,
};

class MemoryRouter {
  constructor() {
    const values = new Map();
    this.object = new ProviderRouter({ storage: {
      async get(key) { return values.get(key); },
      async put(key, value) { values.set(key, structuredClone(value)); },
      async transaction(operation) { return operation(this); },
    } });
  }
  fetch(url, init) { return this.object.fetch(new Request(url, init)); }
}

const env = (pool = "openrouter") => ({
  OPENROUTER_API_KEY: "synthetic-openrouter-key",
  CEREBRAS_API_KEY: "synthetic-cerebras-key",
  GROQ_API_KEY: "synthetic-groq-key",
  PREFERENCE_PROVIDER_POOL: pool,
  PROVIDER_ROUTER: { get() { return new MemoryRouter(); }, idFromName: name => name },
});

function clientRequest(body, { path = "/interpret", method = "POST", version = "1" } = {}) {
  const headers = { "content-type": "application/json" };
  if (version !== null) headers["X-A2B-Prompt-Version"] = version;
  return new Request(new URL(path, "https://a2b.example"), { method, headers, ...(method === "GET" ? {} : { body }) });
}

function completion(content) { return Response.json({ choices: [{ message: { content } }] }); }

test("routes to a configured provider with structured input and its own credential", async () => {
  const text = "Stay indoors";
  const current = { preset: "balanced", max_extra_minutes: 5, fewer_floor_changes: true };
  const request = clientRequest(JSON.stringify({ text, current: { ...current, user_id: "drop" }, route_id: "drop" }));
  const actualRequests = [];
  const response = await handlePreference(request, env("cerebras"), async (input, init) => {
    actualRequests.push(new Request(input, init));
    return completion(JSON.stringify(preference));
  });

  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), preference);
  assert.equal(actualRequests.length, 1);
  const upstream = actualRequests[0];
  assert.equal(upstream.url, "https://api.cerebras.ai/v1/chat/completions");
  assert.equal(upstream.headers.get("authorization"), "Bearer synthetic-cerebras-key");
  const payload = await upstream.json();
  assert.equal(payload.model, "qwen-3.8-27b");
  assert.equal(payload.response_format.type, "json_schema");
  assert.equal(payload.response_format.json_schema.strict, true);
  assert.deepEqual(JSON.parse(payload.messages[1].content), { text, current });
});

test("uses OpenRouter's free-model router with structured outputs", async () => {
  let upstream;
  const response = await handlePreference(clientRequest(JSON.stringify({ text: "Stay indoors" })), env(), async (input, init) => {
    upstream = new Request(input, init);
    return completion(JSON.stringify(preference));
  });
  assert.equal(response.status, 200);
  const payload = await upstream.json();
  assert.equal(payload.model, "openrouter/free");
  assert.equal(payload.max_tokens, 512);
  assert.equal(payload.response_format.type, "json_schema");
  assert.equal(payload.response_format.json_schema.strict, true);
  assert.deepEqual(payload.reasoning, { effort: "none" });
});

test("allows a provider response after the former 3.5-second budget", async () => {
  const response = await handlePreference(
    clientRequest(JSON.stringify({ text: "Stay indoors" })),
    env("openrouter"),
    async () => new Promise(resolve => {
      setTimeout(() => resolve(completion(JSON.stringify(preference))), 4_100);
    }),
  );
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), preference);
});

test("applies one deadline across the complete provider failover sequence", async () => {
  const configured = env("openrouter,cerebras");
  configured.PREFERENCE_REQUEST_TIMEOUT_MS = "80";
  let calls = 0;
  let secondSignal;
  const response = await handlePreference(
    clientRequest(JSON.stringify({ text: "Stay indoors" })),
    configured,
    async (_input, { signal }) => {
      calls += 1;
      if (calls === 1) return new Response(null, { status: 429 });
      secondSignal = signal;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => resolve(completion(JSON.stringify(preference))), 200);
        signal.addEventListener("abort", () => {
          clearTimeout(timer);
          reject(signal.reason);
        }, { once: true });
      });
    },
  );
  assert.equal(response.status, 504);
  assert.equal(calls, 2);
  assert.equal(secondSignal.aborted, true);
});

test("accepts a structured completion returned as an object", async () => {
  const response = await handlePreference(
    clientRequest(JSON.stringify({ text: "Stay indoors" })),
    env(),
    async () => Response.json({ choices: [{ finish_reason: "stop", message: { content: preference } }] }),
  );
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), preference);
});

test("uses weighted round robin across requests and orders fallbacks", async () => {
  const router = new MemoryRouter();
  const candidates = [
    { id: "a", weight: 2 }, { id: "b", weight: 1 },
  ];
  const select = async () => (await (await router.fetch("https://router.internal/select", {
    method: "POST", body: JSON.stringify(candidates),
  })).json());
  const first = await select();
  const second = await select();
  const third = await select();
  assert.deepEqual([first[0], second[0], third[0]], ["a", "a", "b"]);
  assert.deepEqual(first, ["a", "b"]);
});

test("cools down repeatedly failing providers and keeps a last-resort route", async () => {
  const router = new MemoryRouter();
  const candidates = [{ id: "a", weight: 1 }, { id: "b", weight: 1 }];
  const report = (id) => router.fetch("https://router.internal/report", {
    method: "POST", body: JSON.stringify({ id, success: false }),
  });
  const select = () => router.fetch("https://router.internal/select", {
    method: "POST", body: JSON.stringify(candidates),
  }).then(response => response.json());
  await report("a");
  assert.equal((await select()).length, 2);
  await report("a");
  assert.deepEqual(await select(), ["b"]);
  await report("b");
  assert.deepEqual(await select(), ["b"]);
  await report("b");
  assert.deepEqual(await select(), ["a"]);
});

test("falls back after an upstream failure and reports recovery state", async () => {
  const shared = new MemoryRouter();
  const configured = env("openrouter,cerebras");
  configured.PROVIDER_ROUTER = { ...configured.PROVIDER_ROUTER, get() { return shared; } };
  const calls = [];
  const response = await handlePreference(clientRequest(JSON.stringify({ text: "Stay indoors" })), configured,
    async (url) => {
      calls.push(url);
      return url.includes("openrouter") ? new Response(null, { status: 429 }) : completion(JSON.stringify(preference));
    });
  assert.equal(response.status, 200);
  assert.equal(calls.length, 2);
  assert.ok(calls[0].includes("openrouter"));
  assert.ok(calls[1].includes("cerebras"));

  const order = await shared.fetch("https://router.internal/select", {
    method: "POST", body: JSON.stringify([{ id: "openrouter/particle-ai/particle-1:free", weight: 1 }, { id: "cerebras/qwen-3.8-27b", weight: 1 }]),
  }).then(result => result.json());
  assert.ok(order.includes("cerebras/qwen-3.8-27b"));
});

test("keeps provider routing available if the shared scheduler is down", async () => {
  const configured = env("cerebras");
  configured.PROVIDER_ROUTER = {
    idFromName: name => name,
    get: () => ({ fetch: async () => { throw new Error("scheduler unavailable"); } }),
  };
  const response = await handlePreference(clientRequest(JSON.stringify({ text: "Stay indoors" })), configured,
    async () => completion(JSON.stringify(preference)));
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), preference);
});

test("rejects invalid requests before upstream calls and reports missing credentials", async () => {
  const body = JSON.stringify({ text: "Fastest" });
  const invalidRequests = [
    clientRequest(body, { path: "/other" }), clientRequest(body, { method: "GET" }),
    clientRequest(body, { version: "2" }), clientRequest(body, { version: null }),
    clientRequest("{"), clientRequest(JSON.stringify({ text: 24 })), clientRequest(JSON.stringify({ text: " " })),
  ];
  let calls = 0;
  for (const request of invalidRequests) {
    const response = await handlePreference(request, env(), async () => { calls += 1; return completion(JSON.stringify(preference)); });
    assert.ok(response.status >= 400 && response.status < 500, String(response.status));
  }
  assert.equal(calls, 0);
  const noKey = env();
  delete noKey.OPENROUTER_API_KEY;
  assert.equal((await handlePreference(clientRequest(body), noKey)).status, 503);
});

test("returns 502 when every configured upstream completion is unusable", async () => {
  const request = clientRequest(JSON.stringify({ text: "Fastest" }));
  const failures = [
    () => new Response("quota", { status: 429 }), () => new Response("invalid envelope"),
    () => completion("invalid structured content"), () => completion("[]"), () => { throw new Error("offline"); },
  ];
  for (const failure of failures) {
    const response = await handlePreference(request.clone(), env("openrouter"), async () => failure());
    assert.equal(response.status, 502);
  }
});
