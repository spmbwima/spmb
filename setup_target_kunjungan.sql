-- =========================================================
-- KUNJUNGAN TARGET SISWA (tombol Kunjungi -> Fix / Ragu / Tidak Berminat)
-- Prasyarat: setup_portal_siswa.sql, setup_keamanan.sql, setup_panitia_sso.sql,
--            setup_target_mirip.sql, setup_guru_ks.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- Alur: panitia/admin menekan "Kunjungi" di daftar Target Siswa -> konfirmasi
-- -> database mencatat akun, waktu (jam), tanggal, dan hari -> panitia memilih
-- hasil: Fix / Ragu / Tidak Berminat.
-- Dipakai Panel Panitia, Panel Admin, dan Portal Guru/Staf (tab "Daftar Target",
-- semua kelas, tanpa tombol Hapus).
-- Akun dicatat di SERVER (bukan dari browser):
--   - masuk lewat PDP (tiket SSO)  -> nama guru/staf akun PDP
--   - masuk dengan sandi admin     -> "Admin"
--   - masuk dengan sandi panitia   -> "Panitia"
-- Satu target boleh dikunjungi berkali-kali; riwayat tersimpan (tiap kunjungan = 1 baris,
-- tidak pernah ditimpa), yang tampil utama adalah kunjungan terbaru dan riwayat bisa dibuka.
-- Bila kunjungan belum ada hasil (kosong / 'Belum Ada Hasil'), target boleh dikunjungi ulang
-- oleh guru yang sama maupun guru lain; kunjungan lama tanpa hasil otomatis dicatat 'Belum Ada Hasil'. Guru/staf: setelah status ditetapkan TERKUNCI (tidak bisa
-- diubah atau dikunjungi lagi); hanya panitia/admin yang bisa mengubahnya. Hari/tanggal/jam ditampilkan WIB dari kolom visited_at.
-- =========================================================

create table if not exists public.spmb_target_kunjungan (
  id          uuid primary key default gen_random_uuid(),
  target_id   uuid not null references public.spmb_target(id) on delete cascade,
  akun_id     text,                       -- id akun PDP (bila masuk lewat PDP)
  akun_nama   text not null,
  akun_peran  text not null,              -- 'panitia' | 'admin'
  visited_at  timestamptz not null default now(),
  status      text check (status in ('fix', 'ragu', 'tidak_berminat', 'belum')),
  status_at   timestamptz
);
create index if not exists spmb_target_kunjungan_target_idx on public.spmb_target_kunjungan (target_id, visited_at desc);
-- Tabel lama (sebelum status 'belum'): longgarkan aturan nilai status
alter table public.spmb_target_kunjungan drop constraint if exists spmb_target_kunjungan_status_check;
alter table public.spmb_target_kunjungan add constraint spmb_target_kunjungan_status_check
  check (status is null or status in ('fix', 'ragu', 'tidak_berminat', 'belum'));
alter table public.spmb_target_kunjungan enable row level security;   -- tanpa policy = tidak bisa diakses API publik
revoke all on public.spmb_target_kunjungan from anon, authenticated;

-- ---------- Siapa yang sedang masuk (internal) ----------
-- Diterima: sandi panitia/admin, tiket PDP panitia, atau tiket PDP guru/staf (Portal Guru).
create or replace function public.spmb_kunjungan_akun(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb; adm boolean;
begin
  if left(coalesce(p_pass, ''), 4) = 'sso.' then
    c := spmb_sso_claims(p_pass, 'panitia');
    if c is not null then
      return jsonb_build_object('id', c->>'id', 'nama', coalesce(nullif(trim(c->>'n'), ''), 'Panitia'), 'peran', 'panitia');
    end if;
    c := coalesce(spmb_sso_claims(p_pass, 'guru'), spmb_sso_claims(p_pass, 'wali'));
    if c is null then
      perform pg_sleep(0.5);
      raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
    end if;
    return jsonb_build_object('id', c->>'id', 'nama', coalesce(nullif(trim(c->>'n'), ''), 'Guru'), 'peran', 'guru');
  end if;
  perform spmb_require('panitia', p_pass);   -- tolak bila sandi salah
  select exists (select 1 from spmb_auth where role = 'admin'
                 and pass_hash = crypt(coalesce(p_pass, ''), pass_hash)) into adm;
  if adm then return jsonb_build_object('id', null, 'nama', 'Admin', 'peran', 'admin'); end if;
  return jsonb_build_object('id', null, 'nama', 'Panitia', 'peran', 'panitia');
end $$;
revoke all on function public.spmb_kunjungan_akun(text) from public, anon, authenticated;

-- ---------- Portal Guru/Staf: SEMUA target (semua kelas), hanya baca ----------
-- Berbeda dengan spmb_target_wali yang hanya mengembalikan target dari kelas yang diampu.
create or replace function public.spmb_target_semua_guru(p_pass text)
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
  return spmb_target_plus(array(select id from spmb_target));
end $$;

-- ---------- Catat kunjungan ----------
-- Guru/staf tidak bisa mengunjungi lagi target yang statusnya sudah final (Fix/Ragu/Tidak Berminat).
-- Status 'Belum Ada Hasil' tidak terkunci: guru lain boleh mengunjungi.
create or replace function public.spmb_target_kunjungi(p_pass text, p_target_id text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare a jsonb; r spmb_target_kunjungan; last_status text;
begin
  a := spmb_kunjungan_akun(p_pass);
  if not exists (select 1 from spmb_target where id::text = p_target_id) then
    raise exception 'Target tidak ditemukan';
  end if;
  if a->>'peran' = 'guru' then
    select k.status into last_status from spmb_target_kunjungan k
    where k.target_id::text = p_target_id order by k.visited_at desc limit 1;
    if last_status is not null and last_status <> 'belum' then
      raise exception 'Status target ini sudah ditetapkan dan tidak bisa diubah. Hubungi panitia jika ada perubahan.';
    end if;
  end if;
  -- Kunjungan sebelumnya yang belum diberi hasil ditutup sebagai 'Belum Ada Hasil' (riwayat tetap utuh)
  update spmb_target_kunjungan set status = 'belum', status_at = now()
  where target_id::text = p_target_id and status is null;
  insert into spmb_target_kunjungan(target_id, akun_id, akun_nama, akun_peran)
  values (p_target_id::uuid, a->>'id', left(a->>'nama', 150), a->>'peran')
  returning * into r;
  return to_jsonb(r);
end $$;

-- ---------- Simpan hasil: Fix / Ragu / Tidak Berminat ----------
-- Guru/staf hanya bisa menetapkan status final SEKALI (kosong/Belum Ada Hasil -> Fix/Ragu/Tidak Berminat).
-- Mengubah status final = panitia/admin.
create or replace function public.spmb_target_kunjungan_hasil(p_pass text, p_id text, p_status text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare a jsonb; cur spmb_target_kunjungan; r spmb_target_kunjungan;
begin
  a := spmb_kunjungan_akun(p_pass);
  if p_status not in ('fix', 'ragu', 'tidak_berminat', 'belum') then raise exception 'Hasil kunjungan tidak valid'; end if;
  select * into cur from spmb_target_kunjungan where id::text = p_id;
  if not found then raise exception 'Data kunjungan tidak ditemukan'; end if;
  -- Hasil hanya untuk kunjungan terbaru; kunjungan lama tetap sebagai riwayat
  if exists (select 1 from spmb_target_kunjungan n where n.target_id = cur.target_id and n.visited_at > cur.visited_at) then
    raise exception 'Kunjungan ini sudah punya kunjungan yang lebih baru. Muat ulang daftar target.';
  end if;
  if cur.status is not null and cur.status <> 'belum' and a->>'peran' = 'guru' then
    raise exception 'Status sudah ditetapkan dan tidak bisa diubah. Hubungi panitia jika ada perubahan.';
  end if;
  update spmb_target_kunjungan set status = p_status, status_at = now()
  where id = cur.id
  returning * into r;
  return to_jsonb(r);
end $$;

-- ---------- Semua kunjungan (terbaru dulu; riwayat ikut terkirim) ----------
create or replace function public.spmb_target_kunjungan_all(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_kunjungan_akun(p_pass);
  return (select coalesce(jsonb_agg(to_jsonb(k) order by k.visited_at desc), '[]'::jsonb)
          from spmb_target_kunjungan k);
end $$;

-- ---------- Hak eksekusi ----------
do $$
declare f text;
begin
  foreach f in array array[
    'spmb_target_kunjungi(text,text)',
    'spmb_target_kunjungan_hasil(text,text,text)',
    'spmb_target_kunjungan_all(text)',
    'spmb_target_semua_guru(text)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated, service_role', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
