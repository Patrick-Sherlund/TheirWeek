import {
  backend,
  handler,
  HttpFailure,
  identity,
  json,
  rpc,
  uuidPattern,
} from "../_shared/backend.ts";

type Receipt = {
  id: string;
  request_id: string;
  code: string;
  expires_at: string;
  first_name: string;
  last_name: string;
  email: string;
  status: string;
};
type Dispatch = { sent: true } | { busy: true } | {
  lease: string;
  from: string;
  sender: string;
  uncertain: boolean;
  template_version?: number;
};

function emailOK(address: string) {
  const [local, domain, extra] = address.split("@");
  return !extra && address.split("@").length === 2 && address.length <= 254 &&
    local.length <= 64 &&
    local.split(".").every((word) =>
      /^[A-Z0-9!#$%&'*+/=?^_`{|}~-]+$/i.test(word)
    ) &&
    domain.includes(".") &&
    domain.split(".").every((part) =>
      /^[A-Z0-9](?:[A-Z0-9-]{0,61}[A-Z0-9])?$/i.test(part)
    );
}
function escapeHTML(text: string) {
  return text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(
    ">",
    "&gt;",
  )
    .replaceAll('"', "&quot;").replaceAll("'", "&#39;");
}
function message(
  receipt: Receipt,
  sender: string,
  from: string,
  version: number,
) {
  // URLComponents on iOS decodes percent escapes and treats literal + as +.
  const names = receipt.first_name ? "&first=" + encodeURIComponent(receipt.first_name) +
    "&last=" + encodeURIComponent(receipt.last_name) : "";
  const link = "theirweek://join?code=" + encodeURIComponent(receipt.code) + names;
  // Invitations already dispatched under the earlier templates must replay
  // byte-for-byte with their original provider idempotency key.
  const lead = !receipt.first_name
    ? sender + " invited you to share their family calendar as a co-parent on TheirWeek."
    : version >= 3
    ? sender + " invited " + receipt.first_name + " to join the family as a co-parent on TheirWeek."
    : sender + " invited you to join their family as a co-parent on TheirWeek.";
  let help: string;
  if (version >= 3) {
    help = "Open the link on iPhone and sign in with the account for this email address. Tap Join family in TheirWeek to accept. Alternatively, enter code " +
      receipt.code + " in the app.";
  } else if (version === 1) {
    help = "On your iPhone, open the link and sign in to request to join. You can also enter code " +
      receipt.code + " in TheirWeek. " + sender + " will confirm your request.";
  } else {
    help = "Open the link on your iPhone and sign in with the account for this email address. Tap Join family in TheirWeek to accept. You can also enter code " +
      receipt.code + " in the app.";
  }
  return {
    from,
    to: [receipt.email],
    subject: sender + " invited " + (receipt.first_name || "you") + " to TheirWeek",
    html: "<p>" + escapeHTML(lead) + '</p><p><a href="' + escapeHTML(link) +
      '">Join family</a></p><p>' + escapeHTML(help) + "</p>",
    text: lead + "\n\nJoin family: " + link + "\n\n" + help,
  };
}

function providerFailure(status: number, name: string, headers: Headers) {
  if (status === 429 && name === "daily_quota_exceeded") {
    const reset = new Date();
    reset.setUTCHours(24, 0, 0, 0);
    return json({
      error: "The free daily email limit has been reached.",
      retry_at: reset.toISOString(),
    }, 429);
  }
  if (status === 429 && name === "monthly_quota_exceeded") {
    return json({
      error:
        "The free monthly email limit has been reached. Try again when the next monthly sending period begins.",
    }, 429);
  }
  if (status === 429) {
    const seconds = Number(headers.get("Retry-After"));
    const retryAt = seconds > 0 && seconds < 86400
      ? new Date(Date.now() + seconds * 1000).toISOString()
      : undefined;
    return json({
      error: retryAt
        ? "Email delivery is busy."
        : "Email delivery is busy. Try again shortly.",
      retry_at: retryAt,
    }, 429);
  }
  return json({
    error:
      "Invitation delivery could not be confirmed. Try again with the same address.",
  }, 503);
}

export const sendParentInvitation = handler(async (request) => {
  const { user, token } = await identity(request);
  const body = await request.json().catch(() => null);
  const value = (field: string) =>
    typeof body?.[field] === "string" ? body[field].trim() as string : "";
  const family = value("family_id"), operation = value("request_id");
  const first = value("first_name"),
    last = value("last_name"),
    email = value("email");
  if (!uuidPattern.test(family) || !uuidPattern.test(operation)) {
    throw new HttpFailure(400, "Choose a family and try again.");
  }
  if (
    Boolean(first) !== Boolean(last) || [...first + " " + last].length > 100 ||
    /\p{Cc}/u.test(first + last)
  ) {
    throw new HttpFailure(
      400,
      "Enter the co-parent’s first and last name, up to 100 characters in total.",
    );
  }
  if (!emailOK(email)) {
    throw new HttpFailure(400, "Complete the email address after @.");
  }
  const prepared = await backend(
    "/rest/v1/rpc/prepare_parent_invitation_email",
    token,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        p_family_id: family,
        p_request_id: operation,
        p_first_name: first,
        p_last_name: last,
        p_email: email,
      }),
    },
  );
  if (!prepared.ok) {
    const reason = (await prepared.json().catch(() => ({}))).message;
    if (prepared.status === 401 || prepared.status === 403) {
      throw new HttpFailure(
        403,
        "A parent in the selected family can send this invitation.",
      );
    }
    if (reason === "Add a first name in Family before sending." ||
        reason === "Add your first name in Family before sending.") {
      throw new HttpFailure(409, "Add a first name in Family before sending.");
    }
    if (
      reason === "A co-parent invitation is already open. Review it in Family settings." || reason ===
        "The delivery window has closed. Check the invitation before sending again."
    ) throw new HttpFailure(409, reason);
    if (reason === "Invite limit reached") {
      throw new HttpFailure(
        429,
        "The hourly invitation limit has been reached. Try again in an hour.",
      );
    }
    throw new HttpFailure(
      prepared.status >= 500 ? 503 : 409,
      "Check the invitation in Family, then try again.",
    );
  }
  const receipt = await prepared.json() as Receipt;
  if (receipt.status !== "unsent") return json(receipt);

  const apiKey = Deno.env.get("RESEND_API_KEY")?.trim();
  const from = Deno.env.get("INVITATION_FROM_EMAIL")?.trim() ?? "";
  if (!apiKey || !emailOK(from) || from.toLowerCase().endsWith("@resend.dev")) {
    throw new HttpFailure(
      503,
      "Invitation email is being configured. Try again later.",
    );
  }
  const dispatch = await rpc<Dispatch>("start_parent_invitation_delivery", {
    p_id: receipt.id,
    p_user: user.id,
    p_from: from,
  });
  if ("sent" in dispatch) return json({ ...receipt, status: "sent" });
  if ("busy" in dispatch) {
    throw new HttpFailure(
      409,
      "This invitation is being sent. Try again shortly to check its status.",
    );
  }
  const finish = (providerID: string | null, definiteFailure: boolean) =>
    rpc("finish_parent_invitation_delivery", {
      p_id: receipt.id,
      p_lease: dispatch.lease,
      p_provider_id: providerID,
      p_definite_failure: definiteFailure && !dispatch.uncertain,
    });
  let response: Response;
  try {
    response = await fetch("https://api.resend.com/emails", {
      method: "POST",
      signal: AbortSignal.timeout(15000),
      headers: {
        Authorization: "Bearer " + apiKey,
        "Content-Type": "application/json",
        "Idempotency-Key": "parent-invitation/" + receipt.id,
      },
      body: JSON.stringify(
        message(
          receipt,
          dispatch.sender,
          dispatch.from,
          dispatch.template_version ?? 1,
        ),
      ),
    });
  } catch {
    await finish(null, false);
    return providerFailure(503, "", new Headers());
  }
  const result = await response.json().catch(() => ({}));
  if (!response.ok || typeof result?.id !== "string" || !result.id) {
    // A lost response, timeout or concurrent idempotent request may have sent
    // the email. Preserve the start of the provider's 24-hour replay window.
    const definite = response.status >= 400 && response.status < 500 &&
      ![408, 409].includes(response.status);
    await finish(null, definite);
    return providerFailure(
      response.status,
      result?.name ?? "",
      response.headers,
    );
  }
  await finish(result.id, false);
  return json({ ...receipt, status: "sent" });
});
