// delete-account — MEKAAR 3.0 (HA-03, HA-04)
//
// Supabase Edge Function untuk penghapusan akun permanen dengan:
// 1. Verifikasi JWT sesi aktif (auth.getUser).
// 2. Re-autentikasi kata sandi di server (signInWithPassword) agar JWT curian
//    tidak bisa menghapus akun tanpa mengetahui kata sandi pemilik.
// 3. Eksekusi delete_account_atomic(p_user_id) via service_role.
// 4. Penghapusan objek avatar profil di bucket Storage 'avatars' via Storage API
//    tanpa menghapus avatar grup aktif (group_*) milik anggota lain.

import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

interface DeleteAccountPayload {
  password?: string;
}

function jsonResponse(
  body: Record<string, unknown>,
  status: number,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({ code: "METHOD_NOT_ALLOWED", error: "Method not allowed" }, 405);
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const supabaseServiceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

    if (!supabaseUrl || !supabaseAnonKey || !supabaseServiceRoleKey) {
      console.error("delete-account env tidak lengkap");
      return jsonResponse({ code: "INTERNAL_ERROR", error: "Kesalahan internal server" }, 500);
    }

    const authHeader = req.headers.get("Authorization") ?? "";
    const jwt = authHeader.replace(/^Bearer\s+/i, "").trim();
    if (!jwt) {
      return jsonResponse({ code: "UNAUTHORIZED", error: "Sesi autentikasi tidak ditemukan" }, 401);
    }

    let payload: DeleteAccountPayload;
    try {
      payload = await req.json();
    } catch {
      return jsonResponse({ code: "INVALID_PAYLOAD", error: "Format permintaan tidak valid" }, 400);
    }

    const password = typeof payload.password === "string" ? payload.password : "";
    if (!password) {
      return jsonResponse(
        {
          code: "PASSWORD_REQUIRED",
          error: "Kata sandi wajib diisi untuk menghapus akun secara permanen.",
        },
        400,
      );
    }

    const userClient = createClient(supabaseUrl, supabaseAnonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
      global: { headers: { Authorization: `Bearer ${jwt}` } },
    });

    const { data: userData, error: userErr } = await userClient.auth.getUser(jwt);
    if (userErr || !userData?.user || !userData.user.email) {
      return jsonResponse({ code: "UNAUTHORIZED", error: "Sesi autentikasi tidak valid" }, 401);
    }

    const targetUser = userData.user;

    // HA-03: Verifikasi ulang kata sandi di server menggunakan klien terisolasi
    const reauthClient = createClient(supabaseUrl, supabaseAnonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: reauthData, error: reauthErr } =
      await reauthClient.auth.signInWithPassword({
        email: targetUser.email!,
        password,
      });

    if (reauthErr || !reauthData?.user || reauthData.user.id !== targetUser.id) {
      return jsonResponse(
        {
          code: "INVALID_PASSWORD",
          error: "Kata sandi salah. Verifikasi gagal.",
        },
        403,
      );
    }

    // Eksekusi penghapusan atomik dengan privilege service_role
    const adminClient = createClient(supabaseUrl, supabaseServiceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { error: rpcErr } = await adminClient.rpc("delete_account_atomic", {
      p_user_id: targetUser.id,
    });

    if (rpcErr) {
      const msg = (rpcErr.message || "").toUpperCase();
      if (msg.includes("LEGAL_HOLD_BLOCKED")) {
        return jsonResponse(
          {
            code: "LEGAL_HOLD_BLOCKED",
            error: "Akun sedang dalam penahanan bukti hukum. Penghapusan akun diblokir.",
          },
          403,
        );
      }
      if (msg.includes("ACCOUNT_SUSPENDED")) {
        return jsonResponse(
          {
            code: "ACCOUNT_SUSPENDED",
            error: "Akun yang sedang disuspend tidak dapat dihapus langsung. Hubungi tim dukungan.",
          },
          403,
        );
      }
      if (msg.includes("ACTIVE_SOS_BLOCKED")) {
        return jsonResponse(
          {
            code: "ACTIVE_SOS_BLOCKED",
            error: "Akhiri sesi SOS darurat aktif terlebih dahulu sebelum menghapus akun.",
          },
          409,
        );
      }

      console.error("delete_account_atomic failed:", rpcErr.message);
      return jsonResponse(
        {
          code: "DELETE_FAILED",
          error: "Gagal memproses penghapusan akun di server.",
        },
        500,
      );
    }

    // HA-04: Bersihkan avatar profil pribadi di bucket publik 'avatars' via Storage API
    // setelah transaksi database commit sukses. Avatar grup ('group_*') dipertahankan
    // bila grup tetap berjalan dengan pemilik penerus.
    try {
      const { data: listed } = await adminClient.storage
        .from("avatars")
        .list(targetUser.id, { limit: 100 });

      if (listed && listed.length > 0) {
        const pathsToRemove = listed
          .map((obj) => obj.name)
          .filter((name) => Boolean(name) && !name.startsWith("group_"))
          .map((name) => `${targetUser.id}/${name}`);

        if (pathsToRemove.length > 0) {
          await adminClient.storage.from("avatars").remove(pathsToRemove);
        }
      }
    } catch (storageErr) {
      console.warn("delete-account avatar cleanup warning:", storageErr);
    }

    return jsonResponse({ deleted: true }, 200);
  } catch (err) {
    console.error("delete-account unhandled error:", err);
    return jsonResponse(
      { code: "INTERNAL_ERROR", error: "Terjadi kesalahan internal server." },
      500,
    );
  }
});
