import { allowedBrowserOrigin, db, error, json, sha256Hex, validRegistrationReference } from "../_shared/common.ts";

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return json(req, {});
  if (req.method !== "POST") return error(req, 405, "Method not allowed");
  if (!allowedBrowserOrigin(req)) return error(req, 403, "Origin not allowed");
  try {
    const body = await req.json();
    if (!validRegistrationReference(body.registration_reference) || typeof body.status_token !== "string" || body.status_token.length < 32 || body.status_token.length > 128) return error(req, 400, "Invalid status request");
    const hash = await sha256Hex(body.status_token);
    const rows = await db("/rest/v1/webinar_registrations?select=payment_status,webinar_payments(payment_status)&registration_reference=eq." + encodeURIComponent(body.registration_reference) + "&status_token_hash=eq." + hash + "&limit=1");
    if (!Array.isArray(rows) || rows.length !== 1) return error(req, 404, "Registration not found");
    const attempt = Array.isArray(rows[0].webinar_payments) ? rows[0].webinar_payments[0] : null;
    return json(req, { status: rows[0].payment_status === "Paid" ? "Paid" : attempt?.payment_status || "Pending" });
  } catch (_) { return error(req, 400, "Payment status is unavailable"); }
});
