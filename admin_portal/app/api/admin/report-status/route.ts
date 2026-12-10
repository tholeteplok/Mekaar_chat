import { createClient } from "@/lib/supabase/server";

const ALLOWED_STATUSES = new Set([
  "pending",
  "investigating",
  "resolved",
  "rejected",
]);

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

  const { reportId, status, note } = await req.json();
  if (!reportId || typeof status !== "string" || !ALLOWED_STATUSES.has(status)) {
    return Response.json(
      { error: "reportId dan status laporan yang valid wajib diisi" },
      { status: 400 }
    );
  }

  const clientIp =
    req.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ||
    req.headers.get("cf-connecting-ip")?.trim() ||
    null;

  const { error } = await supabase.rpc("admin_set_report_status", {
    p_report_id: reportId,
    p_status: status,
    p_note: note || null,
    p_admin_id: user.id,
    p_ip_address: clientIp,
  });

  if (error) {
    console.error("[admin_set_report_status error]", error);
    const isKnownGuard =
      error.message.includes("FORBIDDEN") ||
      error.message.includes("INVALID_STATUS") ||
      error.message.includes("NOT_FOUND");
    return Response.json(
      {
        error: isKnownGuard
          ? error.message
          : "Terjadi kesalahan pada server saat memperbarui status laporan.",
      },
      { status: isKnownGuard ? 400 : 500 }
    );
  }

  return Response.json({ success: true });
}
