-- =========================================================
-- GURU / STAF MENAMBAH TARGET (tab "Daftar Target" di Portal Guru/Staf)
-- Prasyarat: setup_portal_siswa.sql, setup_sso_pdp.sql, setup_target_mirip.sql,
--            setup_target_kunjungan.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- Akun penginput dicatat di SERVER dari tiket PDP (nama guru/staf), bukan dari browser.
-- Target guru tampil di kolom "Diinput oleh" dengan label (Guru), ikut penanda
-- "berpotensi sama" / "sudah mendaftar", dan bisa dikunjungi seperti target lain.
-- =========================================================

create or replace function public.spmb_target_add_guru(p_pass text, p_row jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb; r spmb_target; y text; n int; nm text; sid text;
begin
  c := coalesce(spmb_sso_claims(p_pass, 'guru'), spmb_sso_claims(p_pass, 'wali'));
  if c is null then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
  end if;
  nm  := coalesce(nullif(trim(c->>'n'), ''), 'Guru');
  sid := 'guru:' || coalesce(nullif(trim(c->>'id'), ''), nm);

  if p_row is null or jsonb_typeof(p_row) <> 'object' then raise exception 'Data tidak valid'; end if;
  if coalesce(trim(p_row->>'nama'),'') = '' then raise exception 'Nama target wajib diisi'; end if;
  if coalesce(trim(p_row->>'sekolah'),'') = '' then raise exception 'Sekolah wajib diisi'; end if;

  select count(*) into n from spmb_target where siswa_id = sid;
  if n >= 300 then raise exception 'Batas jumlah target per akun tercapai'; end if;

  select year::text into y from spmb_settings where id = 1;
  insert into spmb_target(year, siswa_id, siswa_nama, siswa_kelas, nama, sekolah, desa, dusun, rt, rw, kecamatan)
  values (y, sid, left(nm,150), 'Guru',
          left(trim(p_row->>'nama'),150), left(trim(p_row->>'sekolah'),200),
          left(trim(coalesce(p_row->>'desa','')),100), left(trim(coalesce(p_row->>'dusun','')),100),
          left(trim(coalesce(p_row->>'rt','')),10), left(trim(coalesce(p_row->>'rw','')),10),
          left(trim(coalesce(p_row->>'kecamatan','')),100))
  returning * into r;
  return spmb_target_plus(array[r.id]) -> 0;
end $$;

revoke all on function public.spmb_target_add_guru(text, jsonb) from public;
grant execute on function public.spmb_target_add_guru(text, jsonb) to anon, authenticated, service_role;

notify pgrst, 'reload schema';
