// functions/api/[[path]].js
//
// Cloudflare Pages Function: reverse proxy for the WAEL MCP backend.
//   browser calls  https://<pages-host>/api/<anything>
//   this file calls https://wael-mathacademy.onrender.com/<anything>
//
// Why: *.onrender.com is blocked / DNS-interfered-with by some Egyptian ISPs,
// while pages.dev opens fine. The API then rides on the same hostname as the app,
// so no new domain, no VPN, nothing installed on a student's device.

const UPSTREAM = "https://wael-mathacademy.onrender.com";
const TIMEOUT_MS = 45000; // Render free tier can need ~50s to wake from sleep
const HEALTH_TIMEOUT_MS = 12000;
const CORS_METHODS = "GET,POST,PUT,PATCH,DELETE,OPTIONS";
const CORS_HEADERS = "authorization,content-type,accept,x-api-key";

// Headers that must never be forwarded in either direction.
const HOP_BY_HOP = new Set([
  "connection",
  "keep-alive",
  "proxy-authenticate",
  "proxy-authorization",
  "te",
  "trailer",
  "transfer-encoding",
  "upgrade",
  "host",
  "content-length",
  "cf-connecting-ip",
  "cf-ipcountry",
  "cf-ray",
  "cf-visitor",
  "cf-worker",
  "cdn-loop",
  "x-forwarded-for",
  "x-forwarded-proto",
  "x-real-ip",
]);

export async function onRequest(context) {
  const { request } = context;
  const url = new URL(request.url);

  // "/api/sessions/login" -> "sessions/login";  "/api" -> ""
  const rest = url.pathname.replace(/^\/api\/?/, "");

  if (request.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: preflightHeaders(request) });
  }

  // Diagnostic route. Not a backend path, so nothing real is shadowed.
  if (rest === "__health") {
    return health();
  }

  const target = UPSTREAM + "/" + rest + url.search;

  const headers = new Headers();
  for (const [name, value] of request.headers) {
    const n = name.toLowerCase();
    if (HOP_BY_HOP.has(n)) continue;
    // Origin/Referer: the backend is called server-side here, not by the browser,
    // so dropping them avoids a CORS allowlist rejecting the pages.dev origin.
    if (n === "origin" || n === "referer" || n === "accept-encoding") continue;
    headers.set(name, value);
  }
  // Ask for plain bytes: keeps body and Content-Encoding in sync.
  headers.set("accept-encoding", "identity");

  let body;
  if (request.method !== "GET" && request.method !== "HEAD") {
    body = await request.arrayBuffer();
  }

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
  let upstream;
  try {
    upstream = await fetch(target, {
      method: request.method,
      headers,
      body,
      redirect: "manual", // never bounce a student to the blocked host
      signal: controller.signal,
    });
  } catch (err) {
    const timedOut = controller.signal.aborted;
    return json(
      timedOut ? 504 : 502,
      timedOut ? "timeout" : "upstream_unreachable",
      timedOut
        ? "السيرفر أخد وقت طويل ومردش. استنى شوية وجرّب تاني."
        : "مش قادر أوصل للسيرفر دلوقتي. جرّب تاني بعد شوية.",
      { "x-api-proxy": "pages-function" }
    );
  } finally {
    clearTimeout(timer);
  }

  const outHeaders = new Headers();
  for (const [name, value] of upstream.headers) {
    const n = name.toLowerCase();
    if (HOP_BY_HOP.has(n)) continue;
    // The runtime hands us a decoded body; a stale encoding/length breaks the client.
    if (n === "content-encoding" || n === "content-length") continue;
    // Same-origin: our own CORS headers below replace the upstream's.
    if (n.startsWith("access-control-")) continue;
    outHeaders.set(name, value);
  }

  // If the backend redirects (e.g. FastAPI's trailing-slash 307), keep it on pages.dev.
  const location = outHeaders.get("location");
  if (location && location.startsWith(UPSTREAM)) {
    outHeaders.set("location", "/api" + location.slice(UPSTREAM.length));
  }

  const origin = request.headers.get("origin");
  if (origin) {
    outHeaders.set("access-control-allow-origin", origin);
    outHeaders.append("vary", "Origin");
  }
  outHeaders.set("x-api-proxy", "pages-function");

  // Render answers 503 with an HTML "service waking" page. Replace it with JSON
  // the Flutter app can show instead of hanging or printing markup.
  if (upstream.status === 503) {
    return json(
      503,
      "backend_waking",
      "السيرفر بيصحى دلوقتي (بياخد لحد ٤٥ ثانية). استنى نص دقيقة وجرّب تاني.",
      outHeaders
    );
  }

  return new Response(upstream.body, {
    status: upstream.status,
    statusText: upstream.statusText,
    headers: outHeaders,
  });
}

function preflightHeaders(request) {
  return {
    "access-control-allow-origin": request.headers.get("origin") || "*",
    "access-control-allow-methods": CORS_METHODS,
    "access-control-allow-headers":
      request.headers.get("access-control-request-headers") || CORS_HEADERS,
    "access-control-max-age": "86400",
    vary: "Origin",
    "x-api-proxy": "pages-function",
  };
}

// JSON error body. "detail" mirrors FastAPI, so the app's existing error
// handling shows the Arabic message instead of "Failed to fetch".
function json(status, code, message, extra) {
  const headers = new Headers(extra || {});
  headers.set("content-type", "application/json; charset=utf-8");
  headers.set("cache-control", "no-store");
  return new Response(JSON.stringify({ detail: message, error: code, message: message }), {
    status,
    headers,
  });
}

// GET /api/__health -> proves the Function is in the path and whether Render answers.
async function health() {
  const started = Date.now();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), HEALTH_TIMEOUT_MS);
  let upstreamStatus = 0;
  let upstreamOk = false;
  let error = null;
  try {
    const probe = await fetch(UPSTREAM + "/openapi.json", {
      headers: { "accept-encoding": "identity" },
      signal: controller.signal,
    });
    upstreamStatus = probe.status;
    upstreamOk = probe.ok;
  } catch (err) {
    error = String((err && err.message) || err);
  } finally {
    clearTimeout(timer);
  }
  const payload = {
    proxy: "ok",
    proxy_runtime: "cloudflare-pages-function",
    upstream: UPSTREAM,
    upstream_ok: upstreamOk,
    upstream_status: upstreamStatus,
    latency_ms: Date.now() - started,
    error: error,
    checked_at: new Date().toISOString(),
  };
  return new Response(JSON.stringify(payload, null, 2), {
    status: upstreamOk ? 200 : 502,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      "x-api-proxy": "pages-function",
    },
  });
}