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

  const { targetUserId, isAdmin, reason } = await req.json();

  if (!targetUserId || typeof isAdmin !== "boolean") {
    return Response.json(
      { error: "targetUserId dan isAdmin (boolean) wajib diisi." },
      { status: 400 }
    );
  }

  const clientIp =
    req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ||
    req.headers.get("cf-connecting-ip")?.trim() ||
    null;

  const { error } = await supabase.rpc("admin_set_admin", {
    p_target_user_id: targetUserId,
    p_is_admin: isAdmin,
    p_reason: reason?.trim() || null,
    p_admin_id: user.id,
    p_ip_address: clientIp,
  });

  if (error) {
    console.error("[admin_set_admin error]", error);
    const isConflictGuard =
      error.message.includes("LAST_ADMIN_BLOCKED") ||
      error.message.includes("FORBIDDEN");
    const isNotFound = error.message.includes("NOT_FOUND");
    return Response.json(
      {
        error: isConflictGuard || isNotFound
          ? error.message
          : "Terjadi kesalahan pada server saat mengubah peran administrator.",
      },
      { status: isNotFound ? 404 : isConflictGuard ? 409 : 500 }
    );
  }

  return Response.json({ success: true });
}
