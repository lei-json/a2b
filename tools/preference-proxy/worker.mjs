import contract from "../../app/RouteFinder/Sources/RouteFinder/Resources/preference-contract.json" with { type: "json" };

const providers = {
    openrouter: {
        key: "OPENROUTER_API_KEY",
        model: "openrouter/free",
        endpoint: "https://openrouter.ai/api/v1/chat/completions",
        headers: () => ({ "HTTP-Referer": "https://a2b.app", "X-Title": "A2B" }),
        extra: { provider: { require_parameters: true }, reasoning: { effort: "none" } },
        tokenField: "max_tokens",
        maxTokens: 512,
    },
    cerebras: {
        key: "CEREBRAS_API_KEY",
        model: "qwen-3.8-27b",
        endpoint: "https://api.cerebras.ai/v1/chat/completions",
        headers: () => ({}),
        extra: {},
        tokenField: "max_completion_tokens",
    },
    groq: {
        key: "GROQ_API_KEY",
        model: "openai/gpt-oss-20b",
        endpoint: "https://api.groq.com/openai/v1/chat/completions",
        headers: () => ({}),
        extra: {},
        tokenField: "max_completion_tokens",
    },
};

const maxAttempts = 4;
const defaultRequestTimeoutMs = 20_000;
const cooldownBaseMs = 30_000;
const cooldownMaxMs = 300_000;
const presets = contract.schema.properties.preset.enum.filter(value => value !== null);
const tolerances = contract.schema.properties.outdoor_tolerance.enum.filter(value => value !== null);

function currentPreference(value) {
    if (!value || !presets.includes(value.preset)) return undefined;

    const current = { preset: value.preset };
    if (Number.isInteger(value.max_extra_minutes)) {
        current.max_extra_minutes = Math.max(0, Math.min(15, value.max_extra_minutes));
    }
    if (tolerances.includes(value.outdoor_tolerance)) current.outdoor_tolerance = value.outdoor_tolerance;
    if (typeof value.fewer_floor_changes === "boolean") current.fewer_floor_changes = value.fewer_floor_changes;
    return current;
}

function configuredPool(env) {
    const entries = (env.PREFERENCE_PROVIDER_POOL ?? "openrouter")
        .split(",").map(item => item.trim()).filter(Boolean);
    const pool = [];
    for (const entry of entries) {
        const match = /^(openrouter|cerebras|groq)(?:\/([^@]+))?(?:@(\d+))?$/.exec(entry);
        if (!match) continue;
        const [, providerName, modelOverride, rawWeight] = match;
        const provider = providers[providerName];
        const key = env[provider.key]?.trim();
        if (!key) continue;
        const model = modelOverride?.trim() || provider.model;
        const weight = Math.max(1, Math.min(10, Number(rawWeight) || 1));
        const id = `${providerName}/${model}`;
        const existing = pool.find(item => item.id === id);
        if (existing) existing.weight = Math.min(10, existing.weight + weight);
        else pool.push({ id, providerName, model, key, weight, provider });
    }
    return pool.slice(0, 8);
}

function requestBody(model, text, current, provider) {
    return {
        model,
        messages: [
            { role: "system", content: contract.instructions },
            { role: "user", content: JSON.stringify({ text, current }) },
        ],
        response_format: {
            type: "json_schema",
            json_schema: { name: "a2b_preference", strict: true, schema: contract.schema },
        },
        ...provider.extra,
        [provider.tokenField]: provider.maxTokens ?? 128,
    };
}

async function orderedPool(router, pool) {
    try {
        const response = await router.fetch("https://router.internal/select", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(pool.map(({ id, weight }) => ({ id, weight }))),
        });
        if (response.ok) {
            const order = await response.json();
            if (Array.isArray(order)) {
                const selected = order.map(id => pool.find(item => item.id === id)).filter(Boolean);
                if (selected.length) return selected;
            }
        }
    } catch {
        // A scheduler outage must not make all configured providers unavailable.
    }

    const slots = pool.flatMap(item => Array(item.weight).fill(item.id));
    const start = Math.floor(Math.random() * slots.length);
    const rotated = [...slots.slice(start), ...slots.slice(0, start)];
    return [...new Set(rotated)].map(id => pool.find(item => item.id === id));
}

async function reportAttempt(router, id, success) {
    await router.fetch("https://router.internal/report", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id, success }),
    }).catch(() => {});
}

function safeErrorDetails(error) {
    const details = [];
    let current = error;
    for (let depth = 0; current && depth < 3; depth += 1) {
        const name = current instanceof Error ? current.name : "UnknownError";
        const rawMessage = current instanceof Error ? current.message : String(current);
        const message = rawMessage
            .replace(/Bearer\s+\S+/gi, "Bearer [redacted]")
            .replace(/\b(?:sk|csk|gsk)[-_][A-Za-z0-9_-]{8,}\b/gi, "[redacted]")
            .slice(0, 240);
        const rawCode = current && typeof current === "object" ? current.code : undefined;
        const code = typeof rawCode === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(rawCode) ? rawCode : undefined;
        details.push({ name: String(name).slice(0, 80), message, ...(code ? { code } : {}) });
        current = current instanceof Error ? current.cause : undefined;
    }
    return details;
}

async function callProvider(provider, text, current, upstream, signal) {
    const adapter = provider.provider;
    let response;
    try {
        response = await upstream(adapter.endpoint, {
            method: "POST",
            redirect: "error",
            signal,
            headers: {
                Authorization: `Bearer ${provider.key}`,
                "Content-Type": "application/json",
                ...adapter.headers(),
            },
            body: JSON.stringify(requestBody(provider.model, text, current, adapter)),
        });
    } catch (error) {
        throw new Error("request_failed", { cause: error });
    }
    if (!response.ok) throw new Error(`upstream_status_${response.status}`);
    let envelope;
    try { envelope = await response.json(); } catch { throw new Error("invalid_envelope"); }
    const completion = envelope?.choices?.[0];
    if (completion?.finish_reason === "length") throw new Error("truncated_completion");
    const content = completion?.message?.content;
    let reply;
    try {
        reply = typeof content === "string" ? JSON.parse(content)
            : content && typeof content === "object" && !Array.isArray(content) ? content
                : null;
    } catch { throw new Error("invalid_json"); }
    if (!reply || typeof reply !== "object" || Array.isArray(reply)) throw new Error("invalid_completion");
    return reply;
}

export async function handlePreference(request, env, upstream = fetch) {
    if (new URL(request.url).pathname !== "/interpret") return new Response(null, { status: 404 });
    if (request.method !== "POST") return new Response(null, { status: 405, headers: { Allow: "POST" } });
    if (request.headers.get("X-A2B-Prompt-Version") !== String(contract.version)) return new Response(null, { status: 400 });

    const configuredTimeout = Number(env.PREFERENCE_REQUEST_TIMEOUT_MS);
    const timeoutMs = Number.isSafeInteger(configuredTimeout) && configuredTimeout > 0
        ? configuredTimeout : defaultRequestTimeoutMs;
    const deadline = Date.now() + timeoutMs;

    const pool = configuredPool(env);
    if (!pool.length || !env.PROVIDER_ROUTER) return new Response(null, { status: 503 });

    const input = await request.json().catch(() => null);
    const rawText = typeof input?.text === "string" ? input.text.trim() : "";
    if (!rawText) return new Response(null, { status: 400 });
    const text = Array.from(rawText).slice(0, 200).join("");
    const current = currentPreference(input.current);
    const candidates = await orderedPool(env.PROVIDER_ROUTER.get(env.PROVIDER_ROUTER.idFromName("preference")), pool);
    const attempts = candidates.slice(0, maxAttempts);

    for (const candidate of attempts) {
        const remainingMs = deadline - Date.now();
        if (request.signal.aborted || remainingMs <= 0) return new Response(null, { status: 504 });
        const signal = AbortSignal.any([request.signal, AbortSignal.timeout(remainingMs)]);
        try {
            const reply = await callProvider(candidate, text, current, upstream, signal);
            await reportAttempt(env.PROVIDER_ROUTER.get(env.PROVIDER_ROUTER.idFromName("preference")), candidate.id, true);
            console.info(JSON.stringify({ event: "preference_provider_result", provider: candidate.providerName, model: candidate.model, outcome: "success" }));
            return Response.json(reply, { headers: { "Cache-Control": "no-store" } });
        } catch (error) {
            await reportAttempt(env.PROVIDER_ROUTER.get(env.PROVIDER_ROUTER.idFromName("preference")), candidate.id, false);
            console.info(JSON.stringify({
                event: "preference_provider_result",
                provider: candidate.providerName,
                model: candidate.model,
                outcome: "failure",
                reason: error instanceof Error ? error.message : "unknown",
                ...(error instanceof Error && error.cause ? { upstreamError: safeErrorDetails(error.cause) } : {}),
            }));
            if (request.signal.aborted || Date.now() >= deadline) return new Response(null, { status: 504 });
        }
    }
    if (request.signal.aborted || Date.now() >= deadline) return new Response(null, { status: 504 });
    return new Response(null, { status: 502 });
}

/** Durable weighted round robin. The Worker asks once per request, so all isolates share one cursor. */
export class ProviderRouter {
    constructor(state) { this.state = state; }

    async fetch(request) {
        const path = new URL(request.url).pathname;
        const input = await request.json().catch(() => null);
        if (request.method !== "POST" || !input) return new Response(null, { status: 400 });

        if (path === "/report") {
            if (typeof input.id !== "string" || typeof input.success !== "boolean") return new Response(null, { status: 400 });
            await this.state.storage.transaction(async storage => {
                const health = await storage.get("health") ?? {};
                if (input.success) delete health[input.id];
                else {
                    const failures = Math.min(5, (health[input.id]?.failures ?? 0) + 1);
                    const delay = failures < 2 ? 0 : Math.min(cooldownMaxMs, cooldownBaseMs * 2 ** (failures - 2));
                    health[input.id] = { failures, until: Date.now() + delay };
                }
                await storage.put("health", health);
            });
            return new Response(null, { status: 204 });
        }

        if (path !== "/select" || !Array.isArray(input) || !input.length) return new Response(null, { status: 400 });
        const candidates = input.filter(item => typeof item?.id === "string" && Number.isInteger(item.weight) && item.weight > 0);
        if (!candidates.length) return new Response(null, { status: 400 });
        const order = await this.state.storage.transaction(async storage => {
            const health = await storage.get("health") ?? {};
            const active = candidates.filter(item => !health[item.id] || health[item.id].until <= Date.now());
            const eligible = active.length ? active : [candidates.slice().sort((a, b) => (health[a.id]?.until ?? 0) - (health[b.id]?.until ?? 0))[0]];
            const slots = eligible.flatMap(item => Array(Math.min(10, item.weight)).fill(item.id));
            const fingerprint = eligible.map(item => `${item.id}@${item.weight}`).join(",");
            const saved = await storage.get("cursor");
            const cursor = saved?.fingerprint === fingerprint ? saved.index % slots.length : 0;
            const rotated = [...slots.slice(cursor), ...slots.slice(0, cursor)];
            const unique = [...new Set(rotated)];
            await storage.put("cursor", { fingerprint, index: (cursor + 1) % slots.length });
            return unique;
        });
        return Response.json(order);
    }
}

export default {
    fetch(request, env) { return handlePreference(request, env); }
};
