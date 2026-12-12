import { createClient } from "@/lib/supabase/server";

export async function POST(req: Request) {
  const supabase = await createClient();

  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser();

  if (authError || !user) {
    return Response.json({ error: "Unauthorized" }, { status: 401 });
  }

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
  if (!targetUserId) {
    return Response.json(
      { error: "targetUserId wajib diisi" },
      { status: 400 }
    );
  }

  const clientIp =
    req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ||
    req.headers.get("cf-connecting-ip")?.trim() ||
    null;

  const { error } = await supabase.rpc("admin_unsuspend_user", {
    p_target_user_id: targetUserId,
    p_reason: reason || "Pembekuan akun dicabut oleh administrator",
    p_admin_id: user.id,
    p_ip_address: clientIp,
  });

  if (error) {
    console.error("[admin_unsuspend_user error]", error);
    const isKnownGuard = error.message.includes("FORBIDDEN");
    return Response.json(
      {
        error: isKnownGuard
          ? error.message
          : "Terjadi kesalahan pada server saat mencabut pembekuan akun.",
      },
      { status: isKnownGuard ? 403 : 500 }
    );
  }

  return Response.json({ success: true });
}
