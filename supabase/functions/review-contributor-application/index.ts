import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "jsr:@supabase/server@^1";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};

function json(data: unknown, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function clean(value: unknown, maxLength = 2000): string {
  if (typeof value !== "string") return "";
  return value.trim().slice(0, maxLength);
}

function escapeHtml(value: unknown): string {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

async function hashToken(token: string): Promise<string> {
  const bytes = new TextEncoder().encode(token);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest))
    .map(byte => byte.toString(16).padStart(2, "0"))
    .join("");
}

async function sendApplicantEmail(
  email: string,
  subject: string,
  html: string,
  textBody: string
) {
  const apiKey = Deno.env.get("RESEND_API_KEY");
  if (!apiKey) throw new Error("RESEND_API_KEY is not configured");

  const from =
    Deno.env.get("RESEND_FROM_EMAIL") ||
    "BREAKMATCH Sports Media <applications@send.breakmatch.media>";

  const response = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      "Authorization": `Bearer ${apiKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      from,
      to: [email],
      reply_to: Deno.env.get("BREAKMATCH_ADMIN_EMAIL") || undefined,
      subject,
      html,
      text: textBody,
    }),
  });

  if (!response.ok) {
    const detail = await response.text();
    console.error("Applicant email delivery failed:", detail);
    throw new Error("Applicant email could not be sent");
  }
}

function applicantEmailContent(action: string, name: string, notes: string, siteUrl: string) {
  const safeName = escapeHtml(name);
  const safeNotes = escapeHtml(notes).replace(/\n/g, "<br>");
  const loginUrl = `${siteUrl}/login.html`;

  if (action === "approve") {
    return {
      subject: "Your BREAKMATCH contributor application has been approved",
      html: `
        <div style="font-family:Arial,sans-serif;max-width:620px;margin:auto;color:#17283d;line-height:1.6">
          <div style="background:#071a33;padding:22px 26px;color:#fff;font-size:22px;font-weight:bold;letter-spacing:1px">BREAK<span style="color:#d4a94f">MATCH</span></div>
          <div style="padding:26px">
            <h2 style="color:#071a33">Your application has been approved</h2>
            <p>Hello ${safeName},</p>
            <p>We're delighted to let you know that your application to join the BREAKMATCH contributor network has been approved.</p>
            <p>Your contributor profile has now been added to the BREAKMATCH Global Map.</p>
            <p><strong>Next step:</strong> create your BREAKMATCH account or sign in using the same email address you used for your application. Your approved contributor profile will automatically link to that account.</p>
            <p><a href="${escapeHtml(loginUrl)}" style="display:inline-block;background:#071a33;color:#fff;text-decoration:none;padding:12px 20px;border-radius:5px;font-weight:bold">Access your BREAKMATCH account</a></p>
            <p>Welcome to the network.</p>
            <p><strong>BREAKMATCH Sports Media</strong><br>The Stories Behind The Sport</p>
          </div>
        </div>`,
      text: `Hello ${name},\n\nYour BREAKMATCH contributor application has been approved and your profile has been added to the Global Map.\n\nCreate your BREAKMATCH account or sign in using the same email address you used for your application. Your contributor profile will automatically link to that account.\n\nAccess your account: ${loginUrl}\n\nWelcome to the network.\nBREAKMATCH Sports Media`,
    };
  }

  if (action === "reject") {
    return {
      subject: "Update on your BREAKMATCH contributor application",
      html: `
        <div style="font-family:Arial,sans-serif;max-width:620px;margin:auto;color:#17283d;line-height:1.6">
          <div style="background:#071a33;padding:22px 26px;color:#fff;font-size:22px;font-weight:bold;letter-spacing:1px">BREAK<span style="color:#d4a94f">MATCH</span></div>
          <div style="padding:26px">
            <h2 style="color:#071a33">An update on your application</h2>
            <p>Hello ${safeName},</p>
            <p>Thank you for applying to join the BREAKMATCH contributor network and for taking the time to tell us about your work.</p>
            <p>After reviewing your application, we're unable to offer a place on the network at this time.</p>
            ${notes ? `<p><strong>Additional information:</strong><br>${safeNotes}</p>` : ""}
            <p>Thank you again for your interest in BREAKMATCH.</p>
            <p><strong>BREAKMATCH Sports Media</strong><br>The Stories Behind The Sport</p>
          </div>
        </div>`,
      text: `Hello ${name},\n\nThank you for applying to join BREAKMATCH. After reviewing your application, we're unable to offer a place on the network at this time.\n\n${notes ? "Additional information: " + notes + "\n\n" : ""}Thank you for your interest.\nBREAKMATCH Sports Media`,
    };
  }

  return {
    subject: "More information requested – BREAKMATCH contributor application",
    html: `
      <div style="font-family:Arial,sans-serif;max-width:620px;margin:auto;color:#17283d;line-height:1.6">
        <div style="background:#071a33;padding:22px 26px;color:#fff;font-size:22px;font-weight:bold;letter-spacing:1px">BREAK<span style="color:#d4a94f">MATCH</span></div>
        <div style="padding:26px">
          <h2 style="color:#071a33">We'd like a little more information</h2>
          <p>Hello ${safeName},</p>
          <p>Thank you for applying to join the BREAKMATCH contributor network. Before we can complete our review, could you please provide the following additional information?</p>
          <div style="background:#f2f5f8;padding:16px;border-left:4px solid #d4a94f">${safeNotes || "Please reply to this email with the additional information requested."}</div>
          <p>Please reply directly to this email. Your application remains on our system while we await your response.</p>
          <p><strong>BREAKMATCH Sports Media</strong><br>The Stories Behind The Sport</p>
        </div>
      </div>`,
    text: `Hello ${name},\n\nThank you for applying to join BREAKMATCH. Before we can complete our review, please provide the following additional information:\n\n${notes || "Please reply to this email with the additional information requested."}\n\nYour application remains on our system while we await your response.\n\nBREAKMATCH Sports Media`,
  };
}

export default {
  fetch: withSupabase(
    { auth: "publishable" },
    async (req, ctx) => {
      if (req.method === "OPTIONS") {
        return new Response("ok", { headers: corsHeaders });
      }

      try {
        const url = new URL(req.url);
        const requestBody = req.method === "POST" ? await req.json() : {};
        const token = clean(
          req.method === "GET"
            ? url.searchParams.get("token")
            : requestBody.token,
          200
        );

        if (!token || token.length < 40) {
          return json({ error: "This review link is invalid." }, 400);
        }

        const tokenHash = await hashToken(token);

        if (req.method === "GET") {
          const { data: tokenRecord, error: tokenError } =
            await ctx.supabaseAdmin
              .from("contributor_application_review_tokens")
              .select("id, application_id, admin_user_id, expires_at, used_at")
              .eq("token_hash", tokenHash)
              .maybeSingle();

          if (tokenError) throw tokenError;

          if (
            !tokenRecord ||
            tokenRecord.used_at ||
            new Date(tokenRecord.expires_at).getTime() <= Date.now()
          ) {
            return json({ error: "This review link is invalid, expired or has already been used." }, 410);
          }

          const { data: admin, error: adminError } =
            await ctx.supabaseAdmin
              .from("admin_users")
              .select("user_id")
              .eq("user_id", tokenRecord.admin_user_id)
              .maybeSingle();

          if (adminError) throw adminError;
          if (!admin) return json({ error: "This administrator is no longer authorised." }, 403);

          const { data: application, error: applicationError } =
            await ctx.supabaseAdmin
              .from("contributor_applications")
              .select(`
                id, status, full_name, email, mobile_number, whatsapp_consent,
                home_city, home_region, home_country, country_code, role,
                sports, specialisms, bio, experience, qualifications,
                languages, additional_coverage_locations, portfolio_links,
                availability, location_resolution_status, created_at
              `)
              .eq("id", tokenRecord.application_id)
              .maybeSingle();

          if (applicationError) throw applicationError;
          if (!application) return json({ error: "The application could not be found." }, 404);

          return json({ application });
        }

        if (req.method === "POST") {
          const action = clean(requestBody.action, 30);
          const notes = clean(requestBody.notes, 4000);

          if (!["approve", "reject", "request_info"].includes(action)) {
            return json({ error: "Please choose a valid review action." }, 400);
          }

          if (action === "request_info" && !notes) {
            return json({ error: "Please enter the additional information you need before sending this request." }, 400);
          }

          const { data: result, error: reviewError } =
            await ctx.supabaseAdmin.rpc("review_contributor_application", {
              p_token_hash: tokenHash,
              p_action: action,
              p_admin_notes: notes || null,
            });

          if (reviewError) throw reviewError;
          if (!result?.success) {
            return json({ error: result?.message || "This application has already been reviewed." }, 409);
          }

          // Notify the applicant after the database transaction succeeds.
          let emailSent = false;
          let emailWarning: string | null = null;

          try {
            const { data: application, error: applicationError } =
              await ctx.supabaseAdmin
                .from("contributor_applications")
                .select("full_name, email")
                .eq("id", result.application_id)
                .single();

            if (applicationError) throw applicationError;

            const configuredSiteUrl = Deno.env.get("BREAKMATCH_SITE_URL");
            if (!configuredSiteUrl) throw new Error("BREAKMATCH_SITE_URL is not configured");
            const siteUrl = configuredSiteUrl.replace(/\/$/, "");
            const content = applicantEmailContent(action, application.full_name, notes, siteUrl);
            await sendApplicantEmail(application.email, content.subject, content.html, content.text);
            emailSent = true;
          } catch (emailError) {
            console.error("Application reviewed but applicant email failed:", emailError);
            emailWarning = "The application was updated, but the applicant notification email could not be sent.";
          }

          return json({
            success: true,
            action,
            application_id: result.application_id,
            contributor_id: result.contributor_id ?? null,
            email_sent: emailSent,
            warning: emailWarning,
          });
        }

        return json({ error: "Method not allowed." }, 405);
      } catch (error) {
        console.error("Contributor review error:", error);
        return json(
          { error: error instanceof Error ? error.message : "The review could not be completed." },
          500
        );
      }
    }
  ),
};
