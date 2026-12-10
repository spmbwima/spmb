-- =========================================================
-- MASUK OTOMATIS DARI PDP (Siswa & Wali Kelas)
-- Prasyarat: setup_auth.sql, setup_keamanan.sql, setup_portal_siswa.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
-- Urutan aman: 1) SQL ini  2) deploy Edge Function login-sso-pdp  3) commit index.html baru
--
-- Cara kerja: Edge Function login-sso-pdp memeriksa sesi PDP, lalu menerbitkan
-- TIKET bertanda tangan (HMAC) berlaku 8 jam. Tiket dipakai sebagai pengganti
-- kata sandi pada fungsi portal siswa / wali kelas. Kunci tanda tangan hanya ada
-- di tabel spmb_sso_secret (tidak bisa dibaca lewat API publik).
-- Admin & Panitia TIDAK memakai jalur ini: tetap login manual dengan kata sandi.
-- =========================================================
create extension if not exists pgcrypto with schema extensions;

-- ---------- 1. Kunci tanda tangan (rahasia) ----------
create table if not exists public.spmb_sso_secret (
  id     int primary key default 1 check (id = 1),
  secret text not null
);
alter table public.spmb_sso_secret enable row level security;   -- tanpa policy = tidak bisa diakses API publik
revoke all on public.spmb_sso_secret from anon, authenticated;
insert into public.spmb_sso_secret(id, secret)
values (1, encode(extensions.gen_random_bytes(32), 'hex'))
on conflict (id) do nothing;

-- ---------- 2. Verifikasi tiket (internal) ----------
-- Format tiket: sso.<payload JSON dalam hex>.<hmac-sha256 hex dari bagian payload>
-- Mengembalikan isi payload bila sah, role cocok, dan belum kedaluwarsa; selain itu NULL.
create or replace function public.spmb_sso_claims(p_token text, p_role text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare
  parts text[]; sec text; sig text; pay jsonb;
begin
  if p_token is null or left(p_token, 4) <> 'sso.' then return null; end if;
  parts := string_to_array(p_token, '.');
  if array_length(parts, 1) <> 3 then return null; end if;
  select secret into sec from spmb_sso_secret where id = 1;
  if sec is null then return null; end if;
  sig := encode(hmac(parts[2], sec, 'sha256'), 'hex');
  if sig <> parts[3] then return null; end if;
  begin
    pay := convert_from(decode(parts[2], 'hex'), 'UTF8')::jsonb;
  exception when others then
    return null;
  end;
  if coalesce(pay->>'r', '') <> p_role then return null; end if;
  if coalesce((pay->>'exp')::bigint, 0) < extract(epoch from now())::bigint then return null; end if;
  return pay;
end $$;
revoke all on function public.spmb_sso_claims(text, text) from public, anon, authenticated;

-- ---------- 3. Pemeriksa siswa: tiket PDP (hanya untuk dirinya) ATAU sandi siswa bersama ----------
create or replace function public.spmb_require_siswa_id(p_pass text, p_siswa_id text)
returns void
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb;
begin
  if left(coalesce(p_pass, ''), 4) = 'sso.' then
    c := spmb_sso_claims(p_pass, 'siswa');
    if c is null or coalesce(c->>'id', '') <> coalesce(p_siswa_id, '') then
      perform pg_sleep(0.5);
      raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
    end if;
  else
    perform spmb_require_siswa(p_pass);   -- jalur lama: sandi siswa bersama
  end if;
end $$;
revoke all on function public.spmb_require_siswa_id(text, text) from public, anon, authenticated;

-- ---------- 4. Fungsi target siswa: sekarang menerima tiket PDP ----------
create or replace function public.spmb_target_add(
  p_pass text, p_siswa_id text, p_siswa_nama text, p_siswa_kelas text, p_row jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare r spmb_target; y text; n int;
begin
  perform spmb_require_siswa_id(p_pass, p_siswa_id);
  if coalesce(trim(p_siswa_id),'') = '' or coalesce(trim(p_siswa_nama),'') = '' then
    raise exception 'Identitas siswa tidak valid';
  end if;
  if p_row is null or jsonb_typeof(p_row) <> 'object' then raise exception 'Data tidak valid'; end if;
  if coalesce(trim(p_row->>'nama'),'') = '' then raise exception 'Nama target wajib diisi'; end if;
  if coalesce(trim(p_row->>'sekolah'),'') = '' then raise exception 'Sekolah wajib diisi'; end if;

  select count(*) into n from spmb_target where siswa_id = p_siswa_id;
  if n >= 300 then raise exception 'Batas jumlah target per siswa tercapai'; end if;

  select year::text into y from spmb_settings where id = 1;
  insert into spmb_target(year, siswa_id, siswa_nama, siswa_kelas, nama, sekolah, desa, rt, rw, kecamatan)
  values (y, p_siswa_id, left(trim(p_siswa_nama),150), left(trim(coalesce(p_siswa_kelas,'')),50),
          left(trim(p_row->>'nama'),150), left(trim(p_row->>'sekolah'),200),
          left(trim(coalesce(p_row->>'desa','')),100), left(trim(coalesce(p_row->>'rt','')),10),
          left(trim(coalesce(p_row->>'rw','')),10), left(trim(coalesce(p_row->>'kecamatan','')),100))
  returning * into r;
  return to_jsonb(r);
end $$;

create or replace function public.spmb_target_my(p_pass text, p_siswa_id text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require_siswa_id(p_pass, p_siswa_id);
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc), '[]'::jsonb)
          from spmb_target t where t.siswa_id = p_siswa_id);
end $$;

create or replace function public.spmb_target_delete(p_pass text, p_siswa_id text, p_id text)
returns boolean
language plpgsql security definer
set search_path = public, extensions
as $$
declare n int;
begin
  perform spmb_require_siswa_id(p_pass, p_siswa_id);
  delete from spmb_target where id::text = p_id and siswa_id = p_siswa_id;
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- ---------- 5. Wali Kelas: lihat target siswa di kelas yang diampunya (hanya baca) ----------
create or replace function public.spmb_target_wali(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb;
begin
  c := spmb_sso_claims(p_pass, 'wali');
  if c is null then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.siswa_kelas, t.siswa_nama, t.created_at desc), '[]'::jsonb)
          from spmb_target t
          where lower(trim(coalesce(t.siswa_kelas, ''))) in (
            select lower(trim(x)) from jsonb_array_elements_text(coalesce(c->'kl', '[]'::jsonb)) x));
end $$;

-- ---------- 6. Hak eksekusi ----------
revoke all on function public.spmb_target_add(text, text, text, text, jsonb) from public;
revoke all on function public.spmb_target_my(text, text) from public;
revoke all on function public.spmb_target_delete(text, text, text) from public;
revoke all on function public.spmb_target_wali(text) from public;
grant execute on function public.spmb_target_add(text, text, text, text, jsonb) to anon, authenticated, service_role;
grant execute on function public.spmb_target_my(text, text) to anon, authenticated, service_role;
grant execute on function public.spmb_target_delete(text, text, text) to anon, authenticated, service_role;
grant execute on function public.spmb_target_wali(text) to anon, authenticated, service_role;
