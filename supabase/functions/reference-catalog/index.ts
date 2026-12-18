// Public, active catalogue data only. Never cache jobs, profiles or messages.
type Catalog = "rituals" | "cities";
const catalogs: Record<Catalog, { select: string; order: string }> = {
  rituals: {
    select: "id,slug,name,name_hi,aliases,bookable,claimable,typical_duration_minutes,is_multi_day",
    order: "sort_order.asc,name.asc",
  },
  cities: { select: "id,name,state", order: "name.asc" },
};

function json(value: unknown, status = 200, cache?: string): Response {
  return new Response(JSON.stringify(value), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...(cache ? { "X-Catalog-Cache": cache } : {}) },
  });
}

async function redis(command: unknown[]): Promise<unknown> {
  const url = Deno.env.get("UPSTASH_REDIS_REST_URL");
  const token = Deno.env.get("UPSTASH_REDIS_REST_TOKEN");
  if (!url || !token) return null;
  try {
    const response = await fetch(url, {
      method: "POST",
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: JSON.stringify(command),
      signal: AbortSignal.timeout(1200),
    });
    if (!response.ok) return null;
    const data = await response.json();
    return data.result ?? null;
  } catch {
    return null; // Redis is optional. Supabase remains the source of truth.
  }
}

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);
  let body: { kind?: Catalog; action?: string };
  try {
    body = await request.json();
  } catch {
    return json({ error: "Invalid request" }, 400);
  }
  if (body.action === "invalidate") {
    if (body.kind !== "rituals" && body.kind !== "cities") return json({ error: "Unknown catalogue" }, 400);
    const base = Deno.env.get("SUPABASE_URL");
    const anon = Deno.env.get("SUPABASE_ANON_KEY");
    const bearer = request.headers.get("Authorization");
    if (!base || !anon || !bearer) return json({ error: "Admin sign-in required" }, 401);
    try {
      const userResponse = await fetch(new URL("/auth/v1/user", base), {
        headers: { apikey: anon, Authorization: bearer },
        signal: AbortSignal.timeout(4000),
      });
      if (!userResponse.ok) return json({ error: "Admin sign-in required" }, 401);
      const user = await userResponse.json();
      if (user?.app_metadata?.role !== "admin") return json({ error: "Admin access required" }, 403);
    } catch {
      return json({ error: "Could not verify admin access" }, 503);
    }
    const removed = await redis(["DEL", "purohit:public-catalog:v1:" + body.kind]);
    return json({ invalidated: true }, 200, removed === 1 ? "CLEARED" : "MISS");
  }
  if (body.kind !== "rituals" && body.kind !== "cities") return json({ error: "Unknown catalogue" }, 400);
  const kind = body.kind;
  const key = "purohit:public-catalog:v1:" + kind;
  const cached = await redis(["GET", key]);
  if (typeof cached === "string") {
    try {
      const rows = JSON.parse(cached);
      if (Array.isArray(rows)) return json(rows, 200, "HIT");
    } catch { /* Fetch the source again if the entry is invalid. */ }
  }
  const base = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  if (!base || !anon) return json({ error: "Catalogue unavailable" }, 503);
  const spec = catalogs[kind];
  const url = new URL("/rest/v1/" + kind, base);
  url.searchParams.set("select", spec.select);
  url.searchParams.set("is_active", "eq.true");
  url.searchParams.set("order", spec.order);
  try {
    const response = await fetch(url, {
      headers: { apikey: anon, Authorization: "Bearer " + anon },
      signal: AbortSignal.timeout(5000),
    });
    if (!response.ok) return json({ error: "Catalogue unavailable" }, 503);
    const rows = await response.json();
    if (!Array.isArray(rows)) return json({ error: "Catalogue unavailable" }, 503);
    const written = await redis(["SET", key, JSON.stringify(rows), "EX", 60]);
    return json(rows, 200, written === "OK" ? "MISS" : "BYPASS");
  } catch {
    return json({ error: "Catalogue unavailable" }, 503);
  }
});
