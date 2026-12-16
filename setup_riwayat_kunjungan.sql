-- =========================================================
-- TAB RIWAYAT KUNJUNGAN
-- Prasyarat: setup_target_kunjungan.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
--   Guru / Wali Kelas       : hanya kunjungan miliknya sendiri
--   Panitia                 : semua kunjungan
--   Kepala Sekolah          : semua kunjungan (hanya lihat)
-- Penyaringan dilakukan di database, bukan di browser.
-- =========================================================
create or replace function public.spmb_riwayat_kunjungan(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb; milik text;   -- milik null = tampilkan semua
begin
  if left(coalesce(p_pass, ''), 4) = 'sso.' then
    if spmb_sso_claims(p_pass, 'panitia') is null and spmb_sso_claims(p_pass, 'ks') is null then
      c := coalesce(spmb_sso_claims(p_pass, 'guru'), spmb_sso_claims(p_pass, 'wali'));
      if c is null or coalesce(c->>'id', '') = '' then
        perform pg_sleep(0.5);
        raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
      end if;
      -- akun yang sama bisa tercatat sebagai guru (rapor_g_) atau panitia (rapor_p_)
      milik := regexp_replace(c->>'id', '^rapor_[gp]_', '');
    end if;
  else
    perform spmb_require('panitia', p_pass);
  end if;

  return (
    select coalesce(jsonb_agg(
             to_jsonb(k) || jsonb_build_object(
               'nama', to_jsonb(t)->>'nama', 'sekolah', to_jsonb(t)->>'sekolah',
               'desa', to_jsonb(t)->>'desa', 'dusun', to_jsonb(t)->>'dusun',
               'rt', to_jsonb(t)->>'rt', 'rw', to_jsonb(t)->>'rw',
               'kecamatan', to_jsonb(t)->>'kecamatan')
             order by k.visited_at desc), '[]'::jsonb)
    from spmb_target_kunjungan k
    join spmb_target t on t.id = k.target_id
    where milik is null or regexp_replace(k.akun_id, '^rapor_[gp]_', '') = milik
  );
end $$;

revoke all on function public.spmb_riwayat_kunjungan(text) from public;
grant execute on function public.spmb_riwayat_kunjungan(text) to anon, authenticated, service_role;
notify pgrst, 'reload schema';
