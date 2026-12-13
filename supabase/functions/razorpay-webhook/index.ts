import { constantTimeHexEqual, error, hmacSha256Hex, razorpay, rpc } from "../_shared/common.ts";

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return error(req, 405, "Method not allowed");
  const raw = new Uint8Array(await req.arrayBuffer());
  const signature = req.headers.get("x-razorpay-signature") || "";
  const eventId = req.headers.get("x-razorpay-event-id") || "";
  try {
    const secret = Deno.env.get("RAZORPAY_WEBHOOK_SECRET");
    if (!secret) return error(req, 500, "Webhook is not configured");
    if (!constantTimeHexEqual(signature, await hmacSha256Hex(secret, raw))) return error(req, 401, "Invalid webhook signature");
    if (!eventId || eventId.length > 255) return error(req, 400, "Missing event ID");
    const event = JSON.parse(new TextDecoder().decode(raw));
    const link = event?.payload?.payment_link?.entity;
    const payment = event?.payload?.payment?.entity;
    if (!link || typeof link.id !== "string" || typeof link.reference_id !== "string") return error(req, 400, "Invalid Payment Link event");
    const result = await rpc("process_webinar_payment_link_event", {
      p_event_id: eventId, p_event_type: event.event,
      p_reference_id: link.reference_id, p_link_id: link.id,
      p_payment_id: typeof payment?.id === "string" ? payment.id : "",
      p_amount: link.amount, p_amount_paid: link.amount_paid,
      p_currency: link.currency, p_link_status: link.status,
      p_provider_payment_status: payment?.status || ""
    });
    const cancellations = Array.isArray(result?.attempts_to_cancel) ? result.attempts_to_cancel : [];
    const outcomes = await Promise.all(cancellations.map(async (attempt: any) => {
      if (typeof attempt?.attempt_id !== "string" || typeof attempt?.reference_id !== "string" || typeof attempt?.link_id !== "string") return false;
      try {
        let confirmation: any = null;
        try { confirmation = await razorpay(`/payment_links/${encodeURIComponent(attempt.link_id)}/cancel`, { method: "POST" }); } catch (_) {}
        if (confirmation?.id !== attempt.link_id || confirmation?.reference_id !== attempt.reference_id || confirmation?.status !== "cancelled") {
          // A timeout or already-cancelled response is not proof. Fetch current
          // provider state and persist Cancelled only after an exact confirmation.
          confirmation = await razorpay(`/payment_links/${encodeURIComponent(attempt.link_id)}`);
        }
        if (confirmation?.id !== attempt.link_id || confirmation?.reference_id !== attempt.reference_id || confirmation?.status !== "cancelled") return false;
        return await rpc("confirm_webinar_payment_link_cancel", {
          p_attempt_id: attempt.attempt_id, p_reference_id: attempt.reference_id, p_link_id: attempt.link_id
        }) === true;
      } catch (_) { return false; }
    }));
    if (outcomes.some(ok => !ok)) return error(req, 503, "Another payment link needs reconciliation; cancellation was not confirmed.");
    return new Response(JSON.stringify(result || { received: true }), { status: 200, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
  } catch (_) {
    return error(req, 400, "Webhook could not be processed");
  }
});
