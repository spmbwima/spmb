-- =========================================================
-- MASUK OTOMATIS DARI PDP: GURU & KEPALA SEKOLAH
-- Prasyarat: setup_auth.sql, setup_keamanan.sql, setup_portal_siswa.sql,
--            setup_sso_pdp.sql, setup_target_mirip.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
-- Urutan aman: 1) SQL ini  2) deploy ulang Edge Function login-sso-pdp  3) upload index.html baru
--
-- Hak akses:
--   Kepala Sekolah (ks) : hanya LIHAT data calon siswa (pendaftar) yang sudah terinput.
--   Guru               : lihat daftar pendaftar, INPUT calon siswa (form sama dengan panitia),
--                        EDIT / HAPUS hanya data yang ia input sendiri.
--   Guru + wali kelas  : fungsi guru + lihat target siswa kelas yang diampu.
-- Semua pemeriksaan dilakukan di database lewat tiket SSO bertanda tangan, bukan di browser.
-- =========================================================

-- ---------- 1. Pemilik data: siapa yang menginput ----------
alter table public.spmb_submissions add column if not exists owner_id   text;
alter table public.spmb_submissions add column if not exists owner_nama text;
create index if not exists spmb_submissions_owner_idx on public.spmb_submissions (owner_id);

-- ---------- 2. Pemeriksa tiket guru / KS (internal) ----------
create or replace function public.spmb_require_guru(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb;
begin
  c := spmb_sso_claims(p_pass, 'guru');
  if c is null then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
  end if;
  return c;
end $$;
revoke all on function public.spmb_require_guru(text) from public, anon, authenticated;

-- ---------- 3. Daftar pendaftar: guru ATAU kepala sekolah (hanya baca) ----------
create or replace function public.spmb_sso_list(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb;
begin
  c := coalesce(spmb_sso_claims(p_pass, 'guru'), spmb_sso_claims(p_pass, 'ks'));
  if c is null then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(s) order by s.created_at desc), '[]'::jsonb) from spmb_submissions s);
end $$;

-- ---------- 4. Guru: tambah calon siswa (otomatis tercatat atas nama guru) ----------
create or replace function public.spmb_guru_add(p_pass text, p_data jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb; y text; r spmb_submissions;
begin
  c := spmb_require_guru(p_pass);
  if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'Data tidak valid'; end if;
  if octet_length(p_data::text) > 200000 then raise exception 'Data terlalu besar'; end if;
  select year::text into y from spmb_settings where id = 1;
  insert into spmb_submissions(year, data, source, owner_id, owner_nama)
  values (y, p_data, 'panitia', c->>'id', left(coalesce(c->>'n', ''), 150))
  returning * into r;
  return to_jsonb(r);
end $$;

-- ---------- 5. Guru: ubah data (HANYA milik sendiri) ----------
create or replace function public.spmb_guru_update(p_pass text, p_id text, p_data jsonb)
returns boolean
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb; n int;
begin
  c := spmb_require_guru(p_pass);
  if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'Data tidak valid'; end if;
  if octet_length(p_data::text) > 200000 then raise exception 'Data terlalu besar'; end if;
  update spmb_submissions set data = p_data
  where id::text = p_id and owner_id = c->>'id';
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- ---------- 6. Guru: hapus data (HANYA milik sendiri) ----------
create or replace function public.spmb_guru_delete(p_pass text, p_id text)
returns boolean
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb; n int;
begin
  c := spmb_require_guru(p_pass);
  delete from spmb_submissions where id::text = p_id and owner_id = c->>'id';
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- ---------- 7. Wali kelas: target siswa kelasnya (tiket guru ATAU tiket wali lama) ----------
-- Menggantikan versi di setup_target_mirip.sql. Guru tanpa penugasan wali kelas mendapat daftar kosong.
create or replace function public.spmb_target_wali(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb;
begin
  c := coalesce(spmb_sso_claims(p_pass, 'guru'), spmb_sso_claims(p_pass, 'wali'));
  if c is null then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
  end if;
  return spmb_target_plus(array(
    select t.id from spmb_target t
    where lower(trim(coalesce(t.siswa_kelas, ''))) in (
      select lower(trim(x)) from jsonb_array_elements_text(coalesce(c->'kl', '[]'::jsonb)) x)));
end $$;

-- ---------- 8. Hak eksekusi ----------
do $$
declare f text;
begin
  foreach f in array array[
    'spmb_sso_list(text)',
    'spmb_guru_add(text,jsonb)',
    'spmb_guru_update(text,text,jsonb)',
    'spmb_guru_delete(text,text)',
    'spmb_target_wali(text)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated, service_role', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
