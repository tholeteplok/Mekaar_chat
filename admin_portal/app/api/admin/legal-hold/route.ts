import { createClient } from "@/lib/supabase/server";

export async function POST(req: Request) {
  const supabase = await createClient();

  // 1. Verifikasi otentikasi user via getUser()
  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser();

  if (authError || !user) {
    return Response.json({ error: "Unauthorized" }, { status: 401 });
  }

  // 2. Verifikasi status admin aktif & tidak tersuspensi (Defense in depth)
  const { data: profile } = await supabase
    .from("profiles")
    .select("is_admin, is_suspended")
    .eq("id", user.id)
    .single();

  if (!profile?.is_admin || profile?.is_suspended === true) {
    return Response.json(
      { error: "Forbidden: Hanya Administrator aktif yang berhak." },
      { status: 403 }
    );
  }

  const { targetUserId, active, caseRef } = await req.json();

  if (!targetUserId || typeof active !== "boolean") {
    return Response.json(
      { error: "targetUserId dan active (boolean) wajib diisi" },
      { status: 400 }
    );
  }

  const clientIp =
    req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ||
    req.headers.get("cf-connecting-ip")?.trim() ||
    null;

  // 3. Panggil RPC admin_set_legal_hold dengan p_admin_id & p_ip_address
  const { error } = await supabase.rpc("admin_set_legal_hold", {
    p_target_user_id: targetUserId,
    p_active: active,
    p_case_ref: caseRef || null,
    p_admin_id: user.id,
    p_ip_address: clientIp,
  });

  if (error) {
    console.error("[admin_set_legal_hold error]", error);
    const isKnownGuard = error.message.includes("FORBIDDEN");
    return Response.json(
      {
        error: isKnownGuard
          ? error.message
          : "Terjadi kesalahan pada server saat mengatur status Legal Hold.",
      },
      { status: isKnownGuard ? 403 : 500 }
    );
  }

  return Response.json({ success: true });
}
