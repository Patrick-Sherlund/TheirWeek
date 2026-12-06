import { sendParentInvitation } from "../functions/send-parent-invitation/handler.ts";

const family = "20000000-0000-4000-8000-000000000001";
const issuer = "20000000-0000-4000-8000-000000000002";
const operation = "20000000-0000-4000-8000-000000000003";
const invitation = "20000000-0000-4000-8000-000000000004";
const contact = {
  family_id: family,
  request_id: operation,
  first_name: " Alex & Jay ",
  last_name: " De+Rosa ",
  email: " alexis+family@example.test ",
  sender: "Spoof",
  custody_dates: ["Jan 2"],
};

function assert(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message);
}

type Mode =
  | "success"
  | "lost"
  | "daily"
  | "monthly"
  | "busy"
  | "denied"
  | "providerError";
async function fixture(
  mode: Mode,
  exercise: (state: {
    call: (body?: Record<string, unknown>, auth?: string) => Promise<Response>;
    messages: string[];
    keys: string[];
    delivered: Set<string>;
  }) => Promise<void>,
  templateVersion = 3,
) {
  const original = globalThis.fetch;
  const config = {
    RESEND_API_KEY: "test-key",
    INVITATION_FROM_EMAIL: "team@fixture.test",
    SUPABASE_URL: "http://fixture.invalid",
    SUPABASE_SERVICE_ROLE_KEY: "server",
    SUPABASE_ANON_KEY: "public",
  };
  const prior = Object.keys(config).map((k) => [k, Deno.env.get(k)] as const);
  Object.entries(config).forEach(([k, v]) => Deno.env.set(k, v));
  let sent = false, lease = false, uncertain = false;
  const messages: string[] = [], keys: string[] = [];
  const delivered = new Set<string>();
  const call = (
    body: Record<string, unknown> = contact,
    auth = "Bearer user",
  ) =>
    sendParentInvitation(
      new Request(
        "http://fixture.invalid/functions/v1/send-parent-invitation",
        {
          method: "POST",
          headers: { Authorization: auth },
          body: JSON.stringify(body),
        },
      ),
    );
  globalThis.fetch = async (input, init) => {
    const url = new URL(String(input)), headers = new Headers(init?.headers);
    const args = init?.body ? await new Response(init.body).json() : {};
    if (url.pathname === "/auth/v1/user") {
      return headers.get("Authorization") === "Bearer user"
        ? Response.json({ id: issuer })
        : new Response(null, { status: 401 });
    }
    if (url.pathname.endsWith("/prepare_parent_invitation_email")) {
      assert(
        headers.get("Authorization") === "Bearer user",
        "Prepare must use the signed-in parent’s JWT",
      );
      if (mode === "denied") {
        return Response.json({ message: "No active membership" }, {
          status: 403,
        });
      }
      assert(
        args.p_email === "alexis+family@example.test" &&
          ((args.p_first_name === "Alex & Jay" && args.p_last_name === "De+Rosa") ||
            (args.p_first_name === "" && args.p_last_name === "")),
        "Input trimming",
      );
      return Response.json({
        id: invitation,
        request_id: operation,
        code: "ABCDEFGHJK23",
        expires_at: "2026-11-29T00:00:00Z",
        first_name: args.p_first_name,
        last_name: args.p_last_name,
        email: args.p_email,
        status: sent ? "sent" : "unsent",
      });
    }
    if (url.pathname.endsWith("/start_parent_invitation_delivery")) {
      assert(
        args.p_user === issuer &&
          headers.get("Authorization") === "Bearer server",
        "Lease requires verified issuer and service credential",
      );
      if (lease || mode === "busy") return Response.json({ busy: true });
      lease = true;
      return Response.json({
        lease: "lease",
        from: args.p_from,
        sender: "Patrick",
        uncertain,
        template_version: templateVersion,
      });
    }
    if (url.pathname.endsWith("/finish_parent_invitation_delivery")) {
      assert(
        lease && args.p_lease === "lease" &&
          headers.get("Authorization") === "Bearer server",
        "Receipt needs current service lease",
      );
      sent = !!args.p_provider_id;
      uncertain = !sent && !args.p_definite_failure;
      lease = false;
      return Response.json(null);
    }
    assert(
      url.href === "https://api.resend.com/emails" &&
        headers.get("Authorization") === "Bearer test-key",
      "Only Resend should receive the provider key",
    );
    messages.push(String(init?.body));
    keys.push(headers.get("Idempotency-Key") ?? "");
    if (mode === "lost" || mode === "success") delivered.add(keys[keys.length - 1]);
    if (mode === "lost" && messages.length === 1) {
      throw new Error("Fixture lost the accepted response");
    }
    if (mode === "daily" || mode === "monthly") {
      return Response.json({ name: mode + "_quota_exceeded" }, { status: 429 });
    }
    if (mode === "providerError" && messages.length === 1) {
      return Response.json({ name: "application_error" }, { status: 500 });
    }
    return Response.json({ id: "provider-id" });
  };
  try {
    await exercise({ call, messages, keys, delivered });
  } finally {
    globalThis.fetch = original;
    prior.forEach(([k, v]) =>
      v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v)
    );
  }
}

Deno.test("sends the saved names, destination and one correctly encoded join link; repeat returns the original success", () =>
  fixture("success", async ({ call, messages, keys }) => {
    const receipt = await (await call()).json();
    assert(
      receipt.status === "sent" &&
        receipt.email === "alexis+family@example.test",
      "Missing sent receipt",
    );
    assert((await call()).ok && messages.length === 1, "Duplicate sent");
    const email = JSON.parse(messages[0]);
    assert(
      email.subject === "Patrick invited Alex & Jay to TheirWeek" &&
        email.to.length === 1 && email.from === "team@fixture.test",
      "Wrong envelope",
    );
    assert(
      email.html.match(/<a /g)?.length === 1 &&
        email.html.includes(">Join family</a>") &&
        email.text.includes("Tap Join family in TheirWeek to accept.") &&
        email.text.includes("Patrick invited Alex & Jay to join the family") &&
        email.html.includes("Patrick invited Alex &amp; Jay") &&
        !/\b(you|your|yours|me|my)\b/i.test(email.text) &&
        !email.html.includes("Jan 2"),
      "Body disclosure",
    );
    assert(
      email.html.includes(
        "theirweek://join?code=ABCDEFGHJK23&amp;first=Alex%20%26%20Jay&amp;last=De%2BRosa",
      ),
      "Wrong join link",
    );
    assert(
      keys[0] === "parent-invitation/" + invitation,
      "Key must identify the invitation",
    );
  }));

Deno.test("an in-flight email from before direct acceptance keeps its original provider payload on retry", () =>
  fixture("lost", async ({ call, messages, keys }) => {
    assert((await call()).status === 503 && (await call()).ok, "Retry failed");
    assert(
      messages.length === 2 && messages[0] === messages[1] &&
        keys[0] === keys[1] &&
        JSON.parse(messages[0]).text.endsWith(
          "Patrick will confirm your request.",
        ),
      "Existing idempotency key needs the original invitation template",
    );
  }, 1));

Deno.test("an already dispatched direct invitation retries with the original named subject and body", () =>
  fixture("lost", async ({ call, messages, keys }) => {
    assert((await call()).status === 503 && (await call()).ok, "Retry failed");
    const email = JSON.parse(messages[0]);
    assert(messages[0] === messages[1] && keys[0] === keys[1] &&
      email.text.startsWith("Patrick invited you to join their family") &&
      email.text.includes("Tap Join family in TheirWeek to accept."), "Direct invitation replay changed");
  }, 2));

for (const mode of ["lost", "providerError"] as const) {
  Deno.test(
    mode +
      " preserves the destination and the identical provider request for retry",
    () =>
      fixture(mode, async ({ call, keys, messages }) => {
        assert(
          (await call()).status === 503,
          "Show failure before confirmation",
        );
        assert(
          (await call()).ok && messages.length === 2 &&
            messages[1] === messages[0] && keys[1] === keys[0],
          "Unsafe retry",
        );
      }),
  );
}
for (const mode of ["daily", "monthly"] as const) {
  Deno.test(
    mode + " free quota stops delivery and explains when to retry",
    () =>
      fixture(mode, async ({ call, messages }) => {
        const response = await call(), body = await response.json();
        assert(
          response.status === 429 && body.error.includes("free " + mode) &&
            !body.id && messages.length === 1,
          "Unexpected quota outcome",
        );
        if (mode === "daily") {
          assert(body.retry_at.endsWith("T00:00:00.000Z"), "Wrong UTC reset");
        }
      }),
  );
}
Deno.test("requires verified identity and family authority; rejects incomplete email; busy attempt sends no second email", async () => {
  await fixture("denied", async ({ call, messages }) => {
    assert(
      (await call(contact, "")).status === 401 &&
        (await call(contact, "Bearer expired")).status === 401 &&
        (await call()).status === 403,
      "Authorization",
    );
    const invalid = await call({ ...contact, email: "alexis@example." });
    assert(
      invalid.status === 400 &&
        (await invalid.json()).error ===
          "Complete the email address after @." &&
        !messages.length,
      "Quiet failure",
    );
  });
  await fixture(
    "busy",
    async ({ call, messages }) =>
      assert(
        (await call()).status === 409 && !messages.length,
        "Parallel send",
      ),
  );
});

Deno.test("email-only invitation recovers a lost reply with one delivery and no recipient name in its link", () =>
  fixture("lost", async ({call,messages,keys,delivered}) => {
    const body = {family_id: family, request_id: operation, email: contact.email};
    assert((await call(body)).status === 503, "Unconfirmed delivery acknowledged");
    const receipt = await (await call(body)).json();
    assert(receipt.status === "sent" && receipt.email === contact.email.trim(), "No confirmed email");
    assert((await call(body)).ok && messages.length === 2 && keys[0] === keys[1]
      && messages[0] === messages[1] && delivered.size === 1, "Retry sent a second email");
    const mail = JSON.parse(messages[0]);
    assert(mail.subject === "Patrick invited you to TheirWeek" && mail.text.includes("share their family calendar")
      && mail.text.includes("theirweek://join?code=ABCDEFGHJK23") && !mail.text.includes("&first="),
      "Unnamed invitation inferred a recipient or changed its destination");
  }));

Deno.test("a missing delivery configuration has a plain-language error and sends no mail", () =>
  fixture("success", async ({call,messages}) => {
    Deno.env.delete("INVITATION_FROM_EMAIL");
    const response = await call({family_id:family, request_id:operation, email:contact.email});
    assert(response.status === 503 && (await response.json()).error.includes("being configured")
       && messages.length === 0, "Unavailable sender reported success");
  }));
