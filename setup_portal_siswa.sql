-- =========================================================
-- PORTAL SISWA + TARGET SISWA
-- Prasyarat: setup_auth.sql dan setup_keamanan.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase > SQL Editor.
-- Urutan aman: 1) jalankan SQL ini  2) commit index.html terbaru
-- Sandi awal portal siswa: siswa123  -> SEGERA ganti di Panel Admin > Pengaturan
-- =========================================================

-- ---------- 1. Peran baru 'siswa' di tabel sandi ----------
do $$
declare c record;
begin
  for c in select conname from pg_constraint
           where conrelid = 'public.spmb_auth'::regclass and contype = 'c'
  loop
    execute format('alter table public.spmb_auth drop constraint %I', c.conname);
  end loop;
end $$;
alter table public.spmb_auth
  add constraint spmb_auth_role_check check (role in ('admin','panitia','siswa'));

insert into public.spmb_auth(role, pass_hash)
values ('siswa', extensions.crypt('siswa123', extensions.gen_salt('bf')))
on conflict (role) do nothing;

-- Ganti sandi: sekarang boleh untuk peran siswa juga (tetap wajib sandi admin)
create or replace function public.spmb_set_password(p_admin_pass text, p_role text, p_new text)
returns boolean
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  if p_role not in ('admin','panitia','siswa') then raise exception 'Peran tidak valid'; end if;
  if not spmb_login('admin', p_admin_pass) then return false; end if;
  if p_new is null or length(p_new) < 6 then raise exception 'Kata sandi minimal 6 karakter'; end if;
  update spmb_auth set pass_hash = crypt(p_new, gen_salt('bf')), updated_at = now() where role = p_role;
  return true;
end $$;

-- ---------- 2. Tabel target siswa ----------
create table if not exists public.spmb_target (
  id          uuid primary key default gen_random_uuid(),
  year        text,
  siswa_id    text not null,          -- id baris di Data Guru/Siswa (siswa yang menginput)
  siswa_nama  text not null,
  siswa_kelas text,
  nama        text not null,          -- nama calon siswa (target)
  sekolah     text not null,          -- asal sekolah target
  desa        text,
  rt          text,
  rw          text,
  kecamatan   text,
  created_at  timestamptz not null default now()
);
create index if not exists spmb_target_siswa_idx on public.spmb_target (siswa_id);
alter table public.spmb_target enable row level security;   -- tanpa policy = tidak bisa diakses lewat API publik
revoke all on public.spmb_target from anon, authenticated;

-- ---------- 3. Pemeriksa sandi siswa (internal) ----------
create or replace function public.spmb_require_siswa(p_pass text)
returns void
language plpgsql security definer
set search_path = public, extensions
as $$
declare ok boolean;
begin
  select exists (select 1 from spmb_auth
                 where role = 'siswa' and pass_hash = crypt(coalesce(p_pass,''), pass_hash)) into ok;
  if not ok then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (sandi salah)' using errcode = '42501';
  end if;
end $$;
revoke all on function public.spmb_require_siswa(text) from public, anon, authenticated;

-- ---------- 4. Siswa: tambah / lihat / hapus target MILIKNYA SENDIRI ----------
create or replace function public.spmb_target_add(
  p_pass text, p_siswa_id text, p_siswa_nama text, p_siswa_kelas text, p_row jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare r spmb_target; y text; n int;
begin
  perform spmb_require_siswa(p_pass);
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
  perform spmb_require_siswa(p_pass);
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
  perform spmb_require_siswa(p_pass);
  delete from spmb_target where id::text = p_id and siswa_id = p_siswa_id;
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- ---------- 5. Panitia / Admin: lihat semua target ----------
create or replace function public.spmb_target_all(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require('panitia', p_pass);
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc), '[]'::jsonb) from spmb_target t);
end $$;

create or replace function public.spmb_target_delete_any(p_pass text, p_id text)
returns boolean
language plpgsql security definer
set search_path = public, extensions
as $$
declare n int;
begin
  perform spmb_require('panitia', p_pass);
  delete from spmb_target where id::text = p_id;
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- ---------- 6. Hak eksekusi ----------
revoke all on function public.spmb_target_add(text, text, text, text, jsonb) from public;
revoke all on function public.spmb_target_my(text, text) from public;
revoke all on function public.spmb_target_delete(text, text, text) from public;
revoke all on function public.spmb_target_all(text) from public;
revoke all on function public.spmb_target_delete_any(text, text) from public;
revoke all on function public.spmb_set_password(text, text, text) from public;
grant execute on function public.spmb_target_add(text, text, text, text, jsonb) to anon, authenticated, service_role;
grant execute on function public.spmb_target_my(text, text) to anon, authenticated, service_role;
grant execute on function public.spmb_target_delete(text, text, text) to anon, authenticated, service_role;
grant execute on function public.spmb_target_all(text) to anon, authenticated, service_role;
grant execute on function public.spmb_target_delete_any(text, text) to anon, authenticated, service_role;
grant execute on function public.spmb_set_password(text, text, text) to anon, authenticated, service_role;
