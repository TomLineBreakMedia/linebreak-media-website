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
