-- =========================================================
-- EDIT TARGET SISWA YANG SUDAH TERSIMPAN
-- Prasyarat: setup_portal_siswa.sql, setup_sso_pdp.sql, setup_target_mirip.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- Siswa hanya bisa mengubah target MILIKNYA SENDIRI (siswa_id harus cocok).
-- Waktu input awal (created_at), tahun, dan identitas penginput tidak berubah,
-- jadi urutan "input ke-N" pada penanda berpotensi sama tetap adil.
-- =========================================================

create or replace function public.spmb_target_update(
  p_pass text, p_siswa_id text, p_id text, p_row jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare r spmb_target;
begin
  perform spmb_require_siswa_id(p_pass, p_siswa_id);
  if p_row is null or jsonb_typeof(p_row) <> 'object' then raise exception 'Data tidak valid'; end if;
  if coalesce(trim(p_row->>'nama'),'') = '' then raise exception 'Nama target wajib diisi'; end if;
  if coalesce(trim(p_row->>'sekolah'),'') = '' then raise exception 'Sekolah wajib diisi'; end if;

  update spmb_target set
    nama      = left(trim(p_row->>'nama'), 150),
    sekolah   = left(trim(p_row->>'sekolah'), 200),
    desa      = left(trim(coalesce(p_row->>'desa','')), 100),
    dusun     = left(trim(coalesce(p_row->>'dusun','')), 100),
    rt        = left(trim(coalesce(p_row->>'rt','')), 10),
    rw        = left(trim(coalesce(p_row->>'rw','')), 10),
    kecamatan = left(trim(coalesce(p_row->>'kecamatan','')), 100)
  where id::text = p_id and siswa_id = p_siswa_id
  returning * into r;

  if not found then raise exception 'Target tidak ditemukan atau bukan milik Anda'; end if;
  return spmb_target_plus(array[r.id]) -> 0;
end $$;

revoke all on function public.spmb_target_update(text, text, text, jsonb) from public;
grant execute on function public.spmb_target_update(text, text, text, jsonb) to anon, authenticated, service_role;

notify pgrst, 'reload schema';
