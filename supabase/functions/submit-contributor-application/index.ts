import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "jsr:@supabase/server@^1";

function clean(value: unknown, maxLength = 2000): string {
  if (typeof value !== "string") return "";
  return value.trim().slice(0, maxLength);
}

function normalize(value: string): string {
  return value
    .toLowerCase()
    .normalize("NFD")
    .replace(/[\\u0300-\\u036f]/g, "")
    .replace(/[^a-z0-9 ]/g, "")
    .replace(/\\s+/g, " ")
    .trim();
}

function normalizeCountry(value: string): string {
  const country = normalize(value);

  const aliases: Record<string, string> = {
    "republic of ireland": "ireland",
    "uk": "united kingdom",
    "great britain": "united kingdom",
    "usa": "united states",
    "united states of america": "united states",
  };

  return aliases[country] ?? country;
}

function stringArray(value: unknown): string[] {
  const values = Array.isArray(value)
    ? value
    : typeof value === "string"
      ? value.split(",")
      : [];

  return values
    .filter((item): item is string => typeof item === "string")
    .map(item => item.trim().slice(0, 150))
    .filter(Boolean)
    .slice(0, 30);
}


function escapeHtml(value: unknown): string {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function displayList(value: unknown): string {
  if (Array.isArray(value)) {
    return value.map(item => String(item)).filter(Boolean).join(", ") || "Not provided";
  }
  return "Not provided";
}

async function hashToken(token: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(token)
  );
  return Array.from(new Uint8Array(digest))
    .map(byte => byte.toString(16).padStart(2, "0"))
    .join("");
}

function randomToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  let binary = "";
  bytes.forEach(byte => binary += String.fromCharCode(byte));
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function applicationOverviewHtml(application: Record<string, any>, siteUrl: string, token: string): string {
  const row = (label: string, value: unknown) => `
    <tr>
      <td style="padding:10px 12px;border-bottom:1px solid #e1e7ee;color:#68778a;width:185px;vertical-align:top"><strong>${escapeHtml(label)}</strong></td>
      <td style="padding:10px 12px;border-bottom:1px solid #e1e7ee;color:#17283d;white-space:pre-wrap;overflow-wrap:anywhere">${escapeHtml(value || "Not provided")}</td>
    </tr>`;

  const portfolio = Array.isArray(application.portfolio_links)
    ? application.portfolio_links.map((item: any) => {
        const url = typeof item === "string" ? item : item?.url;
        const label = typeof item === "string" ? item : (item?.label || item?.title || url);
        if (!url || typeof url !== "string" || !/^https?:\/\//i.test(url)) {
          return escapeHtml(label || "Link");
        }
        return `<a href="${escapeHtml(url)}" style="color:#12365c">${escapeHtml(label || url)}</a>`;
      }).join("<br>") || "Not provided"
    : "Not provided";

  const coverage = Array.isArray(application.additional_coverage_locations)
    ? application.additional_coverage_locations.map((item: any) => {
        if (typeof item === "string") return item;
        return [item?.city, item?.region, item?.country].filter(Boolean).join(", ");
      }).filter(Boolean).join("<br>") || "None listed"
    : "None listed";

  const safeCoverage = coverage.includes("<br>")
    ? coverage.split("<br>").map((part: string) => escapeHtml(part)).join("<br>")
    : escapeHtml(coverage);

  const locationStatus = application.location_resolution_status === "resolved"
    ? '<span style="color:#18794e;font-weight:bold">Resolved – ready for map approval</span>'
    : '<span style="color:#a12c2c;font-weight:bold">Not resolved – approval will be blocked until corrected</span>';

  const actionButton = (label: string, action: string, background: string) => `
    <a href="${siteUrl}/application-review.html#token=${encodeURIComponent(token)}&action=${action}" style="display:inline-block;margin:6px 7px 6px 0;padding:12px 18px;background:${background};color:#fff;text-decoration:none;border-radius:5px;font-weight:bold">${label}</a>`;

  return `
    <div style="font-family:Arial,Helvetica,sans-serif;max-width:760px;margin:0 auto;color:#17283d;line-height:1.55">
      <div style="background:#071a33;padding:22px 26px;color:#fff;font-size:23px;font-weight:bold;letter-spacing:1px">BREAK<span style="color:#d4a94f">MATCH</span></div>
      <div style="padding:25px 22px">
        <p style="color:#d4a94f;font-weight:bold;letter-spacing:1px;text-transform:uppercase;font-size:12px">Contributor application · New submission</p>
        <h1 style="color:#071a33;font-size:25px;margin:5px 0 12px">${escapeHtml(application.full_name)}</h1>
        <p>A new journalist / contributor application is ready for your review.</p>
        <h2 style="color:#071a33;font-size:17px;margin:24px 0 8px">Application overview</h2>
        <table role="presentation" style="width:100%;border-collapse:collapse;border:1px solid #e1e7ee">
          ${row("Email address", application.email)}
          ${row("Mobile number", application.mobile_number)}
          ${row("WhatsApp consent", application.whatsapp_consent ? "Yes – applicant opted in" : "No – not opted in")}
          ${row("Home location", [application.home_city, application.home_region, application.home_country].filter(Boolean).join(", "))}
          ${row("Location resolution", application.location_resolution_status === "resolved" ? "Resolved" : "Failed / requires review")}
          ${row("Professional role", application.role)}
          ${row("Sports", displayList(application.sports))}
          ${row("Specialisms", displayList(application.specialisms))}
          ${row("Biography", application.bio)}
          ${row("Experience", application.experience)}
          ${row("Qualifications", application.qualifications)}
          ${row("Languages", displayList(application.languages))}
          <tr><td style="padding:10px 12px;border-bottom:1px solid #e1e7ee;color:#68778a;vertical-align:top"><strong>Portfolio links</strong></td><td style="padding:10px 12px;border-bottom:1px solid #e1e7ee">${portfolio}</td></tr>
          <tr><td style="padding:10px 12px;border-bottom:1px solid #e1e7ee;color:#68778a;vertical-align:top"><strong>Additional coverage</strong></td><td style="padding:10px 12px;border-bottom:1px solid #e1e7ee">${safeCoverage}</td></tr>
          ${row("Availability", application.availability)}
          ${row("Terms accepted", application.terms_accepted ? "Yes" : "No")}
          ${row("Submitted", new Date(application.created_at).toUTCString())}
        </table>
        <div style="margin:18px 0;padding:13px 15px;background:#f2f5f8;border-left:4px solid #d4a94f">${locationStatus}</div>
        <h2 style="color:#071a33;font-size:17px;margin:25px 0 8px">Review this application</h2>
        <p>Choose an action below. The link opens a secure review page and asks you to confirm before making any changes. Opening the email link alone does not approve or reject the application.</p>
        ${actionButton("Approve application", "approve", "#18794e")}
        ${actionButton("Request more information", "request_info", "#12365c")}
        ${actionButton("Reject application", "reject", "#a12c2c")}
        <p style="font-size:12px;color:#68778a;margin-top:22px">These secure review links expire after 7 days and can only be used once. If you did not expect this email, you can ignore it.</p>
      </div>
    </div>`;
}

async function notifyAdminOfApplication(
  application: Record<string, any>,
  admin: any
): Promise<void> {
  const apiKey = Deno.env.get("RESEND_API_KEY");
  const adminEmail = Deno.env.get("BREAKMATCH_ADMIN_EMAIL");
  const adminUserId = Deno.env.get("BREAKMATCH_ADMIN_USER_ID");
  const configuredSiteUrl = Deno.env.get("BREAKMATCH_SITE_URL");
  if (!configuredSiteUrl) throw new Error("BREAKMATCH_SITE_URL is not configured");
  const siteUrl = configuredSiteUrl.replace(/\/$/, "");
  const from = Deno.env.get("RESEND_FROM_EMAIL") ||
    "BREAKMATCH Sports Media <applications@send.breakmatch.media>";

  if (!apiKey || !adminEmail || !adminUserId) {
    throw new Error("Missing RESEND_API_KEY, BREAKMATCH_ADMIN_EMAIL or BREAKMATCH_ADMIN_USER_ID secret");
  }

  const token = randomToken();
  const tokenHash = await hashToken(token);
  const expiresAt = new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();

  const { error: tokenError } = await admin
    .from("contributor_application_review_tokens")
    .insert({
      application_id: application.id,
      admin_user_id: adminUserId,
      token_hash: tokenHash,
      expires_at: expiresAt,
    });

  if (tokenError) throw tokenError;

  const html = applicationOverviewHtml(application, siteUrl, token);
  const response = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      "Authorization": `Bearer ${apiKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      from,
      to: [adminEmail],
      subject: `New BREAKMATCH contributor application – ${application.full_name}`,
      html,
      text: `New contributor application: ${application.full_name}. Review it in the BREAKMATCH admin review page.`,
    }),
  });

  if (!response.ok) {
    const detail = await response.text();
    throw new Error("Resend delivery failed: " + detail);
  }
}

async function resolveLocation(
  city: string,
  region: string,
  country: string,
  apiKey: string,
  admin: any
) {
  try {
    const query = [city, region, country]
      .filter(Boolean)
      .join(", ");

    const url =
      "https://api.geoapify.com/v1/geocode/search" +
      `?text=${encodeURIComponent(query)}` +
      "&format=json&limit=5" +
      `&apiKey=${encodeURIComponent(apiKey)}`;

    const response = await fetch(url);

    if (!response.ok) {
      throw new Error("Location search failed");
    }

    const result = await response.json();
    const results = result.results ?? [];

    const requestedCity = normalize(
      city.replace(/\\bcity\\b/i, "")
    );
    const requestedCountry = normalizeCountry(country);

    const match = results.find((item: any) => {
      const resultCountry = normalizeCountry(
        item.country ?? ""
      );

      const resultCity = normalize(
        item.city ?? item.name ?? ""
      );

      return (
        resultCountry === requestedCountry &&
        (
          resultCity === requestedCity ||
          resultCity === normalize(city)
        )
      );
    });

    if (!match || !match.lat || !match.lon ||
        !match.country_code || !match.place_id) {
      return {
        locationId: null,
        countryCode: null,
        status: "failed",
      };
    }

    const canonicalCity = clean(
      match.city ?? match.name, 150
    );

    const canonicalCountry = clean(match.country, 150);

    const canonicalRegion = clean(
      match.state ?? match.county ?? region, 150
    );

    const { data, error } = await admin.rpc(
      "find_or_create_location",
      {
        p_city: canonicalCity,
        p_region: canonicalRegion || null,
        p_country: canonicalCountry,
        p_country_code: clean(match.country_code, 5).toLowerCase(),
        p_place_type: "city",
        p_geoapify_place_id: match.place_id,
        p_latitude: Number(match.lat),
        p_longitude: Number(match.lon),
      }
    );

    if (error) {
      throw error;
    }

    const location = data?.location ?? data;
    const locationId = location?.location_id ?? data?.location_id;

    if (!locationId) {
      throw new Error("Canonical location was not returned");
    }

    return {
      locationId,
      countryCode: clean(match.country_code, 5).toLowerCase(),
      status: "resolved",
    };
  } catch (error) {
    console.error("Location resolution failed:", error);

    return {
      locationId: null,
      countryCode: null,
      status: "failed",
    };
  }
}

export default {
  fetch: withSupabase(
    { auth: "publishable" },
    async (req, ctx) => {
      if (req.method !== "POST") {
        return Response.json(
          { error: "Method not allowed" },
          { status: 405 }
        );
      }

      try {
        const body = await req.json();

        if (clean(body.website, 200)) {
          return Response.json({ success: true });
        }

        const fullName = clean(body.full_name, 150);
        const email = clean(body.email, 254).toLowerCase();
        const homeCity = clean(body.home_city, 150);
        const homeRegion = clean(body.home_region, 150);
        const homeCountry = clean(body.home_country, 150);
        const role = clean(body.role, 150);

        const mobileInput = clean(body.mobile_number, 40);
        const mobileNumber = mobileInput.replace(/[\\s()-]/g, "");
        const whatsappConsent = body.whatsapp_consent === true;

        const emailValid =
          /^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$/.test(email);

        const mobileValid =
          /^\\+[1-9]\\d{7,14}$/.test(mobileNumber);

        if (
          !fullName ||
          !emailValid ||
          !mobileValid ||
          !homeCity ||
          !homeCountry ||
          !role ||
          body.terms_accepted !== true
        ) {
          return Response.json(
            {
              error:
                "Please check all required fields. Enter your mobile number with its international country code, such as +353 or +44.",
            },
            { status: 400 }
          );
        }

        const since = new Date(
          Date.now() - 30 * 24 * 60 * 60 * 1000
        ).toISOString();

        const { data: existing, error: duplicateError } =
          await ctx.supabaseAdmin
            .from("contributor_applications")
            .select("id")
            .eq("email", email)
            .in("status", [
              "pending",
              "reviewing",
              "info_requested",
            ])
            .gte("created_at", since)
            .limit(1)
            .maybeSingle();

        if (duplicateError) {
          throw duplicateError;
        }

        if (existing) {
          return Response.json(
            {
              error:
                "An application from this email address is already awaiting review.",
            },
            { status: 409 }
          );
        }

        const geoapifyKey = Deno.env.get("GEOAPIFY_API_KEY");

        let location = {
          locationId: null as string | null,
          countryCode: null as string | null,
          status: "failed",
        };

        if (geoapifyKey) {
          location = await resolveLocation(
            homeCity,
            homeRegion,
            homeCountry,
            geoapifyKey,
            ctx.supabaseAdmin
          );
        } else {
          console.error("GEOAPIFY_API_KEY is missing");
        }

        const application = {
          full_name: fullName,
          email,
          mobile_number: mobileNumber,
          whatsapp_consent: whatsappConsent,
          whatsapp_consent_at: whatsappConsent
            ? new Date().toISOString()
            : null,

          home_city: homeCity,
          home_region: homeRegion || null,
          home_country: homeCountry,
          country_code: location.countryCode,

          role,
          sports: stringArray(body.sports),
          specialisms: stringArray(body.specialisms),
          bio: clean(body.bio, 5000) || null,
          experience: clean(body.experience, 5000) || null,
          qualifications: clean(body.qualifications, 3000) || null,
          languages: stringArray(body.languages),

          additional_coverage_locations:
            Array.isArray(body.additional_coverage_locations)
              ? body.additional_coverage_locations.slice(0, 30)
              : [],

          portfolio_links:
            Array.isArray(body.portfolio_links)
              ? body.portfolio_links.slice(0, 20)
              : [],

          availability: clean(body.availability, 1000) || null,

          terms_accepted: true,
          terms_accepted_at: new Date().toISOString(),

          resolved_location_id: location.locationId,
          location_resolution_status: location.status,

          status: "pending",
          submission_source: "contributor_application_form",
        };

        const { data: saved, error: saveError } =
          await ctx.supabaseAdmin
            .from("contributor_applications")
            .insert(application)
            .select("id, status")
            .single();

        if (saveError) {
          throw saveError;
        }

        console.info(
          "Contributor application saved:",
          saved.id
        );

        // Email notification is deliberately non-blocking: a mail outage must
        // never discard a valid application submission.
        try {
          const { data: fullApplication, error: fullApplicationError } =
            await ctx.supabaseAdmin
              .from("contributor_applications")
              .select("*")
              .eq("id", saved.id)
              .single();

          if (fullApplicationError) throw fullApplicationError;

          await notifyAdminOfApplication(fullApplication, ctx.supabaseAdmin);

          await ctx.supabaseAdmin
            .from("contributor_applications")
            .update({
              admin_notification_sent_at: new Date().toISOString(),
              admin_notification_error: null,
            })
            .eq("id", saved.id);
        } catch (notificationError) {
          console.error("Application saved but admin notification failed:", notificationError);

          await ctx.supabaseAdmin
            .from("contributor_applications")
            .update({
              admin_notification_error: String(notificationError).slice(0, 1000),
            })
            .eq("id", saved.id);
        }

        return Response.json({
          success: true,
          application_id: saved.id,
          status: saved.status,
          location_resolution_status: location.status,
          message: "Your application has been received.",
        });
      } catch (error) {
        console.error("Application submission error:", error);

        return Response.json(
          {
            error:
              "We could not process your application. Please try again later.",
          },
          { status: 500 }
        );
      }
    }
  ),
};
