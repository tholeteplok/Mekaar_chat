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

  const { targetUserId, reason } = await req.json();

  if (!targetUserId || !reason) {
    return Response.json(
      { error: "targetUserId dan reason wajib diisi" },
      { status: 400 }
    );
  }

  const clientIp =
    req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ||
    req.headers.get("cf-connecting-ip")?.trim() ||
    null;

  // 3. Panggil RPC dengan p_admin_id & p_ip_address (juga mencabut sesi target di DB)
  const { error } = await supabase.rpc("admin_suspend_user", {
    p_target_user_id: targetUserId,
    p_reason: reason,
    p_admin_id: user.id,
    p_ip_address: clientIp,
  });

  if (error) {
    console.error("[admin_suspend_user error]", error);
    const isKnownGuard =
      error.message.includes("SUSPEND_BLOCKED") ||
      error.message.includes("FORBIDDEN");
    return Response.json(
      {
        error: isKnownGuard
          ? error.message
          : "Terjadi kesalahan pada server saat memproses pembekuan akun.",
      },
      { status: isKnownGuard ? 409 : 500 }
    );
  }

  return Response.json({ success: true });
}
