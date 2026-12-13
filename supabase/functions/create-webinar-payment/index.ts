
import {
  allowedBrowserOrigin,
  error,
  identityRateLimit,
  json,
  PRICE_PAISE,
  razorpay,
  requiredEnv,
  rpc,
  sha256Hex,
  validRegistrationReference,
  validUuid,
  validateRegistration,
  SafeDiagnosticError
} from "../_shared/common.ts";

function logDiagnostic(stage: string, err: unknown) {
  if (err instanceof SafeDiagnosticError) {
    console.error(JSON.stringify({
      event: "WEBINAR_PAYMENT_DIAGNOSTIC",
      stage,
      error_stage: err.stage,
      http_status: err.status,
      error_code: err.code,
      error_details: err.stage === "RAZORPAY_HTTP"
        ? {
            description: err.details.description,
            field: err.details.field,
            reason: err.details.reason,
            source: err.details.source,
            step: err.details.step
          }
        : undefined
    }));
    return;
  }

  const safeName =
    err instanceof Error &&
    /^[A-Za-z0-9_]{1,40}$/.test(err.name)
      ? err.name
      : "UnknownError";

  console.error(JSON.stringify({
    event: "WEBINAR_PAYMENT_DIAGNOSTIC",
    stage,
    error_type: safeName
  }));
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return json(req, {});

  if (req.method !== "POST") {
    return error(req, 405, "Method not allowed");
  }

  if (!allowedBrowserOrigin(req)) {
    return error(req, 403, "Origin not allowed");
  }

  let reserved: any = null;
  let stage = "REQUEST_VALIDATION";

  try {
    const body = await req.json();
    const registration = validateRegistration(body.registration);

    if (
      !validUuid(body.submission_key) ||
      !validUuid(body.attempt_key) ||
      typeof body.status_token !== "string" ||
      body.status_token.length < 32 ||
      body.status_token.length > 128 ||
      !validRegistrationReference(body.registration_reference)
    ) {
      throw new Error("Invalid payment request");
    }

    stage = "CALLBACK_CONFIGURATION";

    const callbackUrl = requiredEnv("WEBINAR_CALLBACK_URL");
    const callback = new URL(callbackUrl);

    if (callback.protocol !== "https:" || !callback.hostname) {
      throw new Error("Approved payment callback URL is not configured");
    }

    const statusHash = await sha256Hex(body.status_token);
    const globalLimitRaw = requiredEnv("WEBINAR_GLOBAL_LIMIT_15M");

    if (
      !/^[1-9]\d{0,2}$/.test(globalLimitRaw) ||
      Number(globalLimitRaw) > 100
    ) {
      throw new Error("Payment request limit is not configured");
    }

    stage = "GLOBAL_RATE_LIMIT";

    await identityRateLimit(
      "all",
      "webinar-global",
      Number(globalLimitRaw),
      900
    );

    stage = "EMAIL_RATE_LIMIT";

    await identityRateLimit(
      registration.email,
      "webinar-email",
      5,
      900
    );

    stage = "MOBILE_RATE_LIMIT";

    await identityRateLimit(
      registration.mobile.replace(/[^\d+]/g, ""),
      "webinar-mobile",
      5,
      900
    );

    stage = "PAYMENT_RESERVATION";

    reserved = await rpc("reserve_webinar_payment_attempt", {
      p_submission_key: body.submission_key,
      p_attempt_key: body.attempt_key,
      p_status_token_hash: statusHash,
      p_registration_reference: body.registration_reference,
      p_razorpay_reference_id: body.registration_reference,
      p_full_name: registration.full_name,
      p_mobile: registration.mobile,
      p_email: registration.email,
      p_address: registration.address
    });

    if (
      !reserved ||
      typeof reserved !== "object" ||
      !validUuid(reserved.attempt_id) ||
      typeof reserved.reference_id !== "string"
    ) {
      throw new Error("Reservation could not be confirmed");
    }

    if (!reserved.should_create) {
      return json(req, {
        attempt_id: reserved.attempt_id,
        reference_id: reserved.reference_id,
        status: reserved.payment_status,
        payment_url: reserved.payment_url || null
      });
    }

    let link: any;

    try {
      stage = "RAZORPAY_CREATE_PAYMENT_LINK";

      link = await razorpay("/payment_links", {
        method: "POST",
        body: JSON.stringify({
          amount: PRICE_PAISE,
          currency: "INR",
          reference_id: reserved.reference_id,
          description: "Learn Crypto Academy Webinar",
          callback_url: callbackUrl,
          callback_method: "get",
          customer: {
            name: registration.full_name,
            email: registration.email,
            contact: registration.mobile
          },
          notes: {
            registration_reference: reserved.reference_id
          }
        })
      });

    } catch (err) {
      logDiagnostic(stage, err);

      stage = "MARK_RAZORPAY_RESULT_UNCERTAIN";

      try {
        await rpc("set_webinar_payment_link_result", {
          p_attempt_id: reserved.attempt_id,
          p_reference_id: reserved.reference_id,
          p_link_id: "",
          p_payment_url: "",
          p_creation_uncertain: true
        });
      } catch (saveError) {
        logDiagnostic(stage, saveError);
      }

      return error(
        req,
        503,
        "Payment link creation needs reconciliation. Retry will not create another link."
      );
    }

    stage = "VALIDATE_RAZORPAY_RESPONSE";

    let shortUrl: URL | null = null;

    try {
      shortUrl = new URL(link?.short_url);
    } catch (_) {
      shortUrl = null;
    }

    const valid =
      link &&
      typeof link.id === "string" &&
      /^plink_[A-Za-z0-9]+$/.test(link.id) &&
      link.reference_id === reserved.reference_id &&
      link.status === "created" &&
      link.amount === PRICE_PAISE &&
      link.currency === "INR" &&
      shortUrl?.protocol === "https:" &&
      !!shortUrl.hostname &&
      !!shortUrl.pathname &&
      shortUrl.pathname !== "/" &&
      !shortUrl.username &&
      !shortUrl.password;

    if (!valid) {
      console.error(JSON.stringify({
        event: "WEBINAR_PAYMENT_DIAGNOSTIC",
        stage,
        error_type: "INVALID_PROVIDER_RESPONSE"
      }));

      stage = "MARK_INVALID_RESPONSE_UNCERTAIN";

      try {
        await rpc("set_webinar_payment_link_result", {
          p_attempt_id: reserved.attempt_id,
          p_reference_id: reserved.reference_id,
          p_link_id: "",
          p_payment_url: "",
          p_creation_uncertain: true
        });
      } catch (saveError) {
        logDiagnostic(stage, saveError);
      }

      return error(
        req,
        503,
        "Payment provider response needs reconciliation."
      );
    }

    stage = "SAVE_PAYMENT_LINK";

    let saved = false;

    try {
      saved = await rpc("set_webinar_payment_link_result", {
        p_attempt_id: reserved.attempt_id,
        p_reference_id: reserved.reference_id,
        p_link_id: link.id,
        p_payment_url: link.short_url,
        p_creation_uncertain: false
      }) === true;

    } catch (saveError) {
      logDiagnostic(stage, saveError);
    }

    if (!saved) {
      stage = "MARK_PAYMENT_RESULT_UNCERTAIN";

      try {
        await rpc("set_webinar_payment_link_result", {
          p_attempt_id: reserved.attempt_id,
          p_reference_id: reserved.reference_id,
          p_link_id: "",
          p_payment_url: "",
          p_creation_uncertain: true
        });
      } catch (saveError) {
        logDiagnostic(stage, saveError);
      }

      return error(
        req,
        503,
        "Payment link persistence needs reconciliation. Retry will not create another link."
      );
    }

    return json(req, {
      attempt_id: reserved.attempt_id,
      reference_id: reserved.reference_id,
      status: "Pending",
      payment_url: link.short_url
    });

  } catch (err) {
    logDiagnostic(stage, err);

    if (err instanceof SafeDiagnosticError) {
      return error(
        req,
        503,
        "Payment service temporarily unavailable. Check diagnostic logs."
      );
    }

    return error(
      req,
      400,
      err instanceof Error
        ? err.message
        : "Payment request failed"
    );
  }
});
