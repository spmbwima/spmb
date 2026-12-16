// =========================================================
// EDGE FUNCTION: login-sso-pdp  (project Supabase SPMB)
// Masuk OTOMATIS ke SPMB dari PDP untuk empat peran:
//   - as = "siswa" : akun siswa PDP        -> Portal Siswa
//   - as = "guru"  : akun guru PDP         -> Portal Guru (lihat pendaftar, input calon siswa,
//                    edit/hapus miliknya sendiri). Bila ia wali kelas (tahun ajaran aktif),
//                    tiket membawa daftar kelas -> tab Target Siswa Kelas muncul.
//   - as = "ks"    : akun Kepala Sekolah   -> Portal Kepala Sekolah (hanya lihat pendaftar)
//   - as = "panitia": guru ATAU staf yang ditugasi "Panitia SPMB" di PDP (tabel panitia_spmb, tahun
//                    ajaran aktif) -> Portal Panitia (masuk otomatis tanpa kata sandi panitia).
//                    Tiket yang sama dipakai dashboard PDP untuk angka ringkasan (spmb_sso_count).
//                    Syarat: setup_panitia_sso.sql sudah dijalankan.
//   - as = "wali"  : (lama) guru wali kelas -> Portal Wali Kelas, tetap didukung
// Admin TIDAK lewat sini (login manual dengan kata sandi).
//
// Alur: PDP mengirim token sesinya -> function memeriksanya ke project RAPOR
// (yang sama dengan PDP) -> bila sah, menerbitkan TIKET bertanda tangan HMAC
// (berlaku 8 jam) yang dipakai SPMB sebagai pengganti kata sandi.
//
// Secret (Edge Functions > Secrets) project SPMB:
//   RAPOR_URL         = https://iejpwxmcqwecejsrezry.supabase.co
//   RAPOR_SERVICE_KEY = service_role key project RAPOR (sama dengan untuk sync-rapor)
// Wajib: matikan "Verify JWT" untuk function ini (SPMB memakai publishable key).
// Prasyarat: setup_sso_pdp.sql sudah dijalankan (tabel spmb_sso_secret).
//
// Request (POST): { token: "<access token sesi PDP>", as: "siswa" | "guru" | "ks" | "wali" | "panitia" }
// Respons: { token: "sso....", role, me: { id, nama, kelas } }
//   siswa: me.kelas = nama kelas (teks);  guru/wali: me.kelas = [daftar nama kelas wali, bisa kosong];
//   ks: me.kelas = []
// =========================================================
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const RAPOR_URL = Deno.env.get("RAPOR_URL") ?? "";
const RAPOR_SERVICE_KEY = Deno.env.get("RAPOR_SERVICE_KEY") ?? "";
const MASA_BERLAKU_DETIK = 8 * 60 * 60;

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...corsHeaders },
  });
}

const norm = (s: unknown) => String(s ?? "").trim().replace(/\s+/g, " ");
const enc = new TextEncoder();
const toHex = (buf: ArrayBuffer | Uint8Array) =>
  Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");

async function hmacHex(data: string, secret: string) {
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return toHex(await crypto.subtle.sign("HMAC", key, enc.encode(data)));
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  if (!RAPOR_URL || !RAPOR_SERVICE_KEY) {
    return json({ error: "Secret RAPOR_URL dan RAPOR_SERVICE_KEY belum diset di Edge Functions project SPMB." }, 500);
  }

  const body = await req.json().catch(() => ({}));
  const token = String(body.token ?? "");
  const sebagai = String(body.as ?? "");
  if (!token) return json({ error: "Sesi PDP tidak ditemukan. Masuk lagi ke PDP, lalu buka SPMB." }, 401);
  if (!["siswa", "guru", "ks", "wali", "panitia"].includes(sebagai)) return json({ error: "Peran tidak dikenal." }, 400);

  try {
    const rapor = createClient(RAPOR_URL, RAPOR_SERVICE_KEY, { auth: { persistSession: false, autoRefreshToken: false } });
    const spmb = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { persistSession: false, autoRefreshToken: false } });

    // 1) token harus sesi PDP yang sah
    const { data: ud, error: ue } = await rapor.auth.getUser(token);
    const user = ud?.user;
    if (ue || !user) return json({ error: "Sesi PDP sudah berakhir. Masuk lagi ke PDP, lalu buka SPMB." }, 401);

    // 2) tahun ajaran aktif
    const { data: taRows, error: taErr } = await rapor.from("tahun_ajaran").select("id").eq("is_aktif", true).limit(1);
    if (taErr) return json({ error: "Rapor: " + taErr.message }, 400);
    const ta = taRows?.[0];
    if (!ta) return json({ error: "Tidak ada tahun ajaran aktif di rapor." }, 400);

    // 3) identitas sesuai peran
    let payload: Record<string, unknown>;
    let me: { id: string; nama: string; kelas: string | string[] };

    if (sebagai === "siswa") {
      const { data: sw, error: se } = await rapor.from("siswa").select("id,nama,status").eq("auth_user_id", user.id).maybeSingle();
      if (se) return json({ error: "Rapor: " + se.message }, 400);
      if (!sw) return json({ error: "Akun ini bukan akun siswa. Pilih Panitia/Admin, atau masuk memakai akun siswa." }, 403);
      if (sw.status && String(sw.status).toLowerCase() !== "aktif") return json({ error: "Akun siswa tidak aktif." }, 403);
      const { data: sk } = await rapor.from("siswa_kelas").select("kelas(nama)").eq("siswa_id", sw.id).eq("tahun_ajaran_id", ta.id).limit(1);
      // deno-lint-ignore no-explicit-any
      const kelas = norm((sk?.[0] as any)?.kelas?.nama);
      me = { id: `rapor_s_${sw.id}`, nama: norm(sw.nama), kelas };
      payload = { r: "siswa", id: me.id, n: me.nama, k: kelas };
    } else if (sebagai === "ks") {
      const { data: pr, error: pe } = await rapor.from("profiles").select("nama,role").eq("id", user.id).maybeSingle();
      if (pe) return json({ error: "Rapor: " + pe.message }, 400);
      if (!pr || pr.role !== "kepsek") return json({ error: "Portal Kepala Sekolah hanya untuk akun Kepala Sekolah." }, 403);
      me = { id: `rapor_k_${user.id}`, nama: norm(pr.nama), kelas: [] };
      payload = { r: "ks", id: me.id, n: me.nama };
    } else if (sebagai === "panitia") {
      const { data: pr, error: pe } = await rapor.from("profiles").select("nama,role").eq("id", user.id).maybeSingle();
      if (pe) return json({ error: "Rapor: " + pe.message }, 400);
      if (!pr || (pr.role !== "guru" && pr.role !== "staf")) return json({ error: "Penugasan Panitia SPMB hanya untuk akun guru atau staf." }, 403);
      const { data: pn, error: pne } = await rapor.from("panitia_spmb").select("id").eq("guru_id", user.id).eq("tahun_ajaran_id", ta.id).limit(1);
      if (pne) return json({ error: "Rapor: " + pne.message }, 400);
      if (!pn?.length) return json({ error: "Anda belum ditugaskan sebagai Panitia SPMB pada tahun ajaran aktif." }, 403);
      me = { id: `rapor_p_${user.id}`, nama: norm(pr.nama), kelas: [] };
      payload = { r: "panitia", id: me.id, n: me.nama };
    } else {
      // "guru" (semua guru) dan "wali" (lama: hanya guru yang punya penugasan wali kelas)
      const { data: pr, error: pe } = await rapor.from("profiles").select("nama,role").eq("id", user.id).maybeSingle();
      if (pe) return json({ error: "Rapor: " + pe.message }, 400);
      // Portal Guru terbuka untuk guru DAN staf; Portal Wali Kelas (lama) tetap hanya guru
      const boleh = !!pr && (pr.role === "guru" || (sebagai === "guru" && pr.role === "staf"));
      if (!boleh) {
        return json({ error: sebagai === "guru" ? "Portal Guru hanya untuk akun guru atau staf." : "Portal Wali Kelas hanya untuk guru yang memiliki penugasan wali kelas." }, 403);
      }
      const { data: wk, error: we } = await rapor.from("wali_kelas").select("kelas(nama)").eq("guru_id", user.id).eq("tahun_ajaran_id", ta.id);
      if (we) return json({ error: "Rapor: " + we.message }, 400);
      // deno-lint-ignore no-explicit-any
      const kl = [...new Set((wk ?? []).map((w: any) => norm(w.kelas?.nama)).filter(Boolean))];
      if (sebagai === "wali" && !kl.length) return json({ error: "Anda tidak memiliki penugasan wali kelas pada tahun ajaran aktif." }, 403);
      me = { id: `rapor_g_${user.id}`, nama: norm(pr.nama), kelas: kl };
      payload = { r: sebagai, id: me.id, n: me.nama, kl };
    }

    // 4) tiket bertanda tangan
    const { data: sec, error: secErr } = await spmb.from("spmb_sso_secret").select("secret").eq("id", 1).maybeSingle();
    if (secErr || !sec?.secret) return json({ error: "Kunci SSO belum ada. Jalankan setup_sso_pdp.sql di Supabase SPMB." }, 500);
    payload.exp = Math.floor(Date.now() / 1000) + MASA_BERLAKU_DETIK;
    const payloadHex = toHex(enc.encode(JSON.stringify(payload)));
    const sig = await hmacHex(payloadHex, sec.secret);

    return json({ token: `sso.${payloadHex}.${sig}`, role: sebagai, me });
  } catch (e) {
    return json({ error: String(e) }, 500);
  }
});
