// request-password-reset — MEKAAR 3.0 (PM-01)
//
// Supabase Edge Function untuk mengirim tautan/OTP pemulihan kata sandi tanpa
// membocorkan apakah username/email terdaftar atau alamat email pengguna ke publik.
//
// Deploy:
//   supabase functions deploy request-password-reset

import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

interface ResetRequestPayload {
  identifier?: string;
}

const RESET_RATE_LIMIT_MAX = 5;
const RESET_RATE_LIMIT_WINDOW_MS = 60_000;
const resetAttempts = new Map<string, { count: number; resetAt: number }>();

function escapeIlikePattern(raw: string): string {
  return raw.replace(/[\\%_]/g, (ch) => `\\${ch}`);
}

function getClientIp(req: Request): string {
  const forwardedFor = req.headers.get("x-forwarded-for");
  if (forwardedFor) {
    const first = forwardedFor.split(",")[0]?.trim();
    if (first) return first;
  }
  return req.headers.get("cf-connecting-ip")?.trim() || "unknown";
}

function checkResetRateLimit(key: string): boolean {
  const now = Date.now();
  const entry = resetAttempts.get(key);
  if (!entry || now >= entry.resetAt) {
    resetAttempts.set(key, { count: 1, resetAt: now + RESET_RATE_LIMIT_WINDOW_MS });
    return true;
  }
  if (entry.count >= RESET_RATE_LIMIT_MAX) {
    return false;
  }
  entry.count += 1;
  return true;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "Method not allowed" }), {
      status: 405,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const supabaseServiceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY");

    if (!supabaseUrl || !supabaseServiceRoleKey || !supabaseAnonKey) {
      console.error("request-password-reset env tidak lengkap");
      return new Response(
        JSON.stringify({ error: "Kesalahan internal server" }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    let payload: ResetRequestPayload;
    try {
      payload = await req.json();
    } catch {
      return new Response(
        JSON.stringify({ error: "Format request tidak valid" }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const identifier = (payload.identifier || "").trim();
    if (!identifier) {
      return new Response(
        JSON.stringify({ error: "Email atau username wajib diisi" }),
        {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const rateKey = `${identifier.toLowerCase()}:${getClientIp(req)}`;
    if (!checkResetRateLimit(rateKey)) {
      return new Response(
        JSON.stringify({
          error: "Terlalu banyak permintaan reset. Coba lagi sebentar.",
        }),
        {
          status: 429,
          headers: {
            ...corsHeaders,
            "Content-Type": "application/json",
            "Retry-After": "60",
          },
        },
      );
    }

    const adminClient = createClient(supabaseUrl, supabaseServiceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });
    const authClient = createClient(supabaseUrl, supabaseAnonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    let targetEmail: string | null = identifier.includes("@") ? identifier : null;
    if (!targetEmail) {
      const { data: profile } = await adminClient
        .from("profiles")
        .select("email")
        .ilike("username", escapeIlikePattern(identifier))
        .maybeSingle();
      if (profile?.email && typeof profile.email === "string") {
        targetEmail = profile.email;
      }
    }

    if (targetEmail) {
      const { error: resetErr } = await authClient.auth.resetPasswordForEmail(
        targetEmail,
        { redirectTo: "mekaarchat://reset-password" },
      );
      if (resetErr) {
        console.warn("resetPasswordForEmail server warning:", resetErr.message);
      }
    } else {
      await new Promise((r) => setTimeout(r, 100 + Math.random() * 80));
    }

    // Respons selalu generik agar keberadaan akun/email tidak pernah bocor (PM-01)
    return new Response(
      JSON.stringify({
        ok: true,
        message:
          "Jika akun terdaftar, tautan dan kode pemulihan telah dikirim ke email Anda.",
      }),
      {
        status: 200,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (err) {
    console.error("request-password-reset error:", err);
    return new Response(
      JSON.stringify({ error: "Terjadi kesalahan internal server" }),
      {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }
});
