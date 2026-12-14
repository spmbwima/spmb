-- =========================================================
-- RINGKASAN JUMLAH PENDAFTAR untuk guru yang ditugasi "Panitia SPMB" (dashboard PDP)
-- Prasyarat: setup_ks_ringkasan.sql sudah dijalankan (fungsi spmb_sso_count).
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- spmb_sso_count sekarang menerima tiket SSO 'ks' (Kepala Sekolah) ATAU 'panitia'
-- (guru yang ditugasi panitia SPMB di PDP). Tetap hanya mengembalikan angka.
-- =========================================================
create or replace function public.spmb_sso_count(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb; y text; r jsonb;
begin
  c := coalesce(spmb_sso_claims(p_pass, 'ks'), spmb_sso_claims(p_pass, 'panitia'));
  if c is null then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
  end if;
  select year::text into y from spmb_settings where id = 1;
  select jsonb_build_object(
    'year', y,
    'jumlah',        count(*) filter (where not coalesce(s.withdrawn, false)),
    'terverifikasi', count(*) filter (where not coalesce(s.withdrawn, false) and coalesce(s.verified, false)),
    'pending',       count(*) filter (where not coalesce(s.withdrawn, false) and not coalesce(s.verified, false)),
    'cabut',         count(*) filter (where coalesce(s.withdrawn, false))
  ) into r
  from spmb_submissions s
  where s.year::text = y;
  return r;
end $$;

revoke all on function public.spmb_sso_count(text) from public;
grant execute on function public.spmb_sso_count(text) to anon, authenticated, service_role;

notify pgrst, 'reload schema';
