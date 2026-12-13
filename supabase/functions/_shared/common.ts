
export const ORIGINS = new Set([
  "https://learncrypto.online",
  "https://www.learncrypto.online",
  "http://127.0.0.1:5500"
]);

export const PRICE_PAISE = 29900;

export function corsHeaders(origin: string | null): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": origin && ORIGINS.has(origin) ? origin : "null",
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
    "Cache-Control": "no-store",
    "Vary": "Origin"
  };
}

export function json(req: Request, data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      ...corsHeaders(req.headers.get("origin")),
      "Content-Type": "application/json"
    }
  });
}

export function error(req: Request, status: number, message: string): Response {
  return json(req, { error: message }, status);
}

export function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) {
    throw new Error("Required server configuration is missing");
  }
  return value;
}

export function publicSupabaseKey(): string {
  return Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ||
    Deno.env.get("SUPABASE_ANON_KEY") ||
    (() => {
      throw new Error("Supabase public key is not configured");
    })();
}

export function validUuid(value: unknown): value is string {
  return typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

export function validateRegistration(value: unknown) {
  if (!value || typeof value !== "object") {
    throw new Error("Invalid registration");
  }

  const input = value as Record<string, unknown>;

  for (const name of ["full_name", "mobile", "email", "address"]) {
    if (typeof input[name] !== "string" || !input[name].trim()) {
      throw new Error("All registration fields are required");
    }
  }

  const registration = {
    full_name: (input.full_name as string).trim(),
    mobile: (input.mobile as string).trim(),
    email: (input.email as string).trim().toLowerCase(),
    address: (input.address as string).trim()
  };

  if (
    registration.full_name.length > 120 ||
    registration.mobile.length > 30 ||
    registration.email.length > 254 ||
    registration.address.length > 1000
  ) {
    throw new Error("A registration field is too long");
  }

  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(registration.email)) {
    throw new Error("Enter a valid email address");
  }

  if (!/^[+\d][\d\s().-]{5,29}$/.test(registration.mobile)) {
    throw new Error("Enter a valid mobile number");
  }

  return registration;
}

// SHA-256 helper
export async function sha256Hex(value: string | Uint8Array): Promise<string> {
  const input = typeof value === "string"
    ? new TextEncoder().encode(value)
    : value;

  const bytes = new Uint8Array(input).buffer as ArrayBuffer;

  return [...new Uint8Array(
    await crypto.subtle.digest("SHA-256", bytes)
  )]
    .map(v => v.toString(16).padStart(2, "0"))
    .join("");
}

// HMAC-SHA256 helper
export async function hmacSha256Hex(
  secret: string,
  bytes: Uint8Array
): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"]
  );

  const data = new Uint8Array(bytes).buffer as ArrayBuffer;

  return [...new Uint8Array(
    await crypto.subtle.sign("HMAC", key, data)
  )]
    .map(v => v.toString(16).padStart(2, "0"))
    .join("");
}

export function constantTimeHexEqual(a: string, b: string): boolean {
  if (!/^[a-f0-9]{64}$/i.test(a) || !/^[a-f0-9]{64}$/i.test(b)) {
    return false;
  }

  let difference = 0;

  for (let i = 0; i < 64; i++) {
    difference |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }

  return difference === 0;
}

export function validRegistrationReference(value: unknown): value is string {
  return typeof value === "string" &&
    /^LCA-[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

export function allowedBrowserOrigin(req: Request): boolean {
  const origin = req.headers.get("origin");
  return !!origin && ORIGINS.has(origin);
}

function baseUrl(): string {
  return requiredEnv("SUPABASE_URL").replace(/\/$/, "");
}

function serviceHeaders(extra: HeadersInit = {}) {
  return new Headers({
    apikey: requiredEnv("DB_SERVICE_KEY"),
    "Content-Type": "application/json",
    ...Object.fromEntries(new Headers(extra))
  });
}

// Safe diagnostic error with Razorpay validation details
export class SafeDiagnosticError extends Error {
  constructor(
    public stage: "DATABASE_HTTP" | "RAZORPAY_HTTP",
    public status: number,
    public code: string,
    public details: {
      description?: string;
      field?: string;
      reason?: string;
      source?: string;
      step?: string;
    } = {}
  ) {
    super(stage);
    this.name = "SafeDiagnosticError";
  }
}

function safeErrorCode(value: unknown): string {
  return typeof value === "string" &&
    /^[A-Z0-9_]{1,40}$/.test(value)
    ? value
    : "UNKNOWN";
}

// Safely extract short diagnostic text
function safeDiagnosticText(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;

  return value
    .replace(/[\r\n\t]/g, " ")
    .slice(0, 180);
}

// Supabase Database request
export async function db(
  path: string,
  init: RequestInit = {}
): Promise<any> {
  const headers = serviceHeaders(init.headers);

  const response = await fetch(baseUrl() + path, {
    ...init,
    headers
  });

  if (!response.ok) {
    const body = await response.json().catch(() => ({}));

    throw new SafeDiagnosticError(
      "DATABASE_HTTP",
      response.status,
      safeErrorCode(body?.code)
    );
  }

  const text = await response.text();

  return text ? JSON.parse(text) : null;
}

// Supabase RPC
export async function rpc(
  name: string,
  args: Record<string, unknown>
): Promise<any> {
  return await db(
    "/rest/v1/rpc/" + encodeURIComponent(name),
    {
      method: "POST",
      body: JSON.stringify(args)
    }
  );
}

// Rate limit
export async function identityRateLimit(
  identity: string,
  category: string,
  limit: number,
  windowSeconds = 900
): Promise<void> {
  const fingerprint = await hmacSha256Hex(
    requiredEnv("RATE_LIMIT_HMAC_SECRET"),
    new TextEncoder().encode(
      category + "|" + identity.trim().toLowerCase()
    )
  );

  const allowed = await rpc(
    "consume_webinar_rate_limit",
    {
      p_fingerprint: fingerprint,
      p_limit: limit,
      p_window_seconds: windowSeconds
    }
  );

  if (allowed !== true) {
    throw new Error("Rate limit exceeded");
  }
}

// Razorpay API request with safe diagnostic details
export async function razorpay(
  path: string,
  init: RequestInit = {}
): Promise<any> {
  const credentials = btoa(
    requiredEnv("RAZORPAY_KEY_ID") +
    ":" +
    requiredEnv("RAZORPAY_KEY_SECRET")
  );

  const response = await fetch(
    "https://api.razorpay.com/v1" + path,
    {
      ...init,
      signal: init.signal || AbortSignal.timeout(12000),
      headers: {
        Authorization: "Basic " + credentials,
        "Content-Type": "application/json",
        ...(init.headers || {})
      }
    }
  );

  const rawBody = await response.text();

  let body: any = {};

  try {
    body = rawBody ? JSON.parse(rawBody) : {};
  } catch {
    body = {};
  }

  if (!response.ok) {
    const err = body?.error || {};

    throw new SafeDiagnosticError(
      "RAZORPAY_HTTP",
      response.status,
      safeErrorCode(err.code),
      {
        description: safeDiagnosticText(err.description),
        field: safeDiagnosticText(err.field),
        reason: safeDiagnosticText(err.reason),
        source: safeDiagnosticText(err.source),
        step: safeDiagnosticText(err.step)
      }
    );
  }

  return body;
}

// Admin authentication
export async function requireAdmin(req: Request): Promise<string> {
  const authorization = req.headers.get("authorization") || "";

  if (!/^Bearer\s+\S+$/i.test(authorization)) {
    throw new Error("Authentication required");
  }

  const authResponse = await fetch(
    baseUrl() + "/auth/v1/user",
    {
      headers: {
        apikey: publicSupabaseKey(),
        Authorization: authorization
      }
    }
  );

  if (!authResponse.ok) {
    throw new Error("Authentication required");
  }

  const user = await authResponse.json();

  if (!validUuid(user?.id)) {
    throw new Error("Authentication required");
  }

  const members = await db(
    "/rest/v1/admin_users?select=user_id&user_id=eq." +
    encodeURIComponent(user.id) +
    "&limit=1"
  );

  if (
    !Array.isArray(members) ||
    members.length !== 1 ||
    members[0]?.user_id !== user.id
  ) {
    throw new Error("Administrator access required");
  }

  return user.id;
}
