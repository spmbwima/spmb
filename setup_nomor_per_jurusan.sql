-- =========================================================
-- NOMOR PENDAFTARAN PER JURUSAN
-- Format : SPMB-<KODE JURUSAN>-<TAHUN AJARAN>-<URUT 3 digit>
--          contoh: SPMB-ANM-2027/2028-001, SPMB-TO-2027/2028-001
-- Urutan dihitung TERPISAH untuk tiap jurusan dan tiap tahun.
--
-- TAHUN AJARAN = isian "Tahun Ajaran" aktif di menu Pengaturan aplikasi
--         (tabel spmb_settings, kolom year), ditulis utuh: 2027/2028.
-- Saat tahun ajaran aktif diganti, urutan tiap jurusan mulai lagi dari 001.
--
-- Jalankan SEKALI di Supabase > SQL Editor (project SPMB).
-- Aman dijalankan ulang. Tidak perlu mengubah index.html.
--
-- Isi:
--   1. Tabel kode jurusan + tahun ajaran aktif (2027/2028)
--   2. Penghitung per jurusan + trigger pembuat nomor otomatis
--   3. Fungsi reset nomor (menggantikan spmb_reset_regno lama)
--   4. Penomoran ULANG pendaftar yang sudah ada (nomor lama disimpan
--      di kolom reg_no_lama sebagai cadangan)
-- =========================================================

-- ---------- 0. Ubah reg_no dari kolom "generated" menjadi kolom biasa ----------
alter table public.spmb_submissions add column if not exists reg_no_lama text;

do $$
begin
  if exists (select 1 from pg_attribute
              where attrelid = 'public.spmb_submissions'::regclass
                and attname = 'reg_no' and attgenerated <> '' and not attisdropped) then
    execute 'update public.spmb_submissions set reg_no_lama = coalesce(reg_no_lama, reg_no)';
    alter table public.spmb_submissions drop column reg_no;
    alter table public.spmb_submissions add column reg_no text;
  end if;
end $$;

create unique index if not exists spmb_submissions_reg_no_uniq
  on public.spmb_submissions (reg_no) where reg_no is not null;

-- ---------- 1. Kode jurusan ----------
create table if not exists public.spmb_jurusan_kode (
  kata_kunci text primary key,
  kode       text not null
);
alter table public.spmb_jurusan_kode enable row level security;
revoke all on public.spmb_jurusan_kode from anon, authenticated;

insert into public.spmb_jurusan_kode (kata_kunci, kode) values
  ('animasi',  'ANM'),
  ('otomotif', 'TO')
on conflict (kata_kunci) do update set kode = excluded.kode;

-- Tambah jurusan lain bila perlu, contoh:
-- insert into public.spmb_jurusan_kode values ('akuntansi','AK') on conflict (kata_kunci) do update set kode = excluded.kode;

-- ---------- 1b. Tahun ajaran aktif ----------
-- Tahun ajaran aktif = isian Tahun Ajaran di menu Pengaturan aplikasi.
-- Diset ke 2027/2028 di sini (sama dengan mengisinya lewat menu Pengaturan).
update public.spmb_settings set year = '2027/2028' where id = 1;

-- ---------- 2. Penghitung + trigger ----------
create table if not exists public.spmb_regno_counter (
  kode     text primary key,
  terakhir integer not null default 0
);
alter table public.spmb_regno_counter enable row level security;
revoke all on public.spmb_regno_counter from anon, authenticated;

alter table public.spmb_submissions add column if not exists reg_no_lama text;

-- Ambil nama jurusan dari data pendaftar (field "jurusan" atau field apa pun yang namanya memuat "jurusan")
create or replace function public.spmb_jurusan_dari(d jsonb)
returns text
language sql immutable
as $$
  select coalesce(
    nullif(btrim(d->>'jurusan'), ''),
    (select nullif(btrim(e.value), '')
       from jsonb_each_text(coalesce(d, '{}'::jsonb)) e
      where e.key ilike '%jurusan%' and nullif(btrim(e.value), '') is not null
      limit 1)
  )
$$;

-- Ubah nama jurusan menjadi kode
create or replace function public.spmb_kode_jurusan(p_nama text)
returns text
language plpgsql stable
set search_path = public
as $$
declare k text; w text[]; s text := '';
begin
  if p_nama is null or btrim(p_nama) = '' then return 'UMUM'; end if;
  select kode into k from spmb_jurusan_kode
   where p_nama ilike '%' || kata_kunci || '%'
   order by length(kata_kunci) desc limit 1;
  if k is not null then return upper(k); end if;
  w := regexp_split_to_array(btrim(regexp_replace(p_nama, '[^[:alnum:] ]', ' ', 'g')), '\s+');
  if array_length(w, 1) = 1 then return upper(left(w[1], 3)); end if;
  select string_agg(upper(left(x, 1)), '') into s from unnest(w) x where x <> '';
  return left(coalesce(nullif(s, ''), 'UMUM'), 4);
end $$;

-- Tahun ajaran dari sebuah isian, bentuk baku "2027/2028".
-- Bila hanya ada satu tahun ("2027") dilengkapi jadi 2027/2028;
-- bila tidak ada angka sama sekali memakai tahun sekarang.
create or replace function public.spmb_tahun_dari(y text)
returns text
language sql immutable
as $$
  select case
    when y ~ '\d{4}\s*/\s*\d{4}'
      then regexp_replace(substring(y from '\d{4}\s*/\s*\d{4}'), '\s', '', 'g')
    when y ~ '\d{4}'
      then substring(y from '\d{4}') || '/' || (substring(y from '\d{4}')::int + 1)::text
    else to_char(now(), 'YYYY') || '/' || (to_char(now(), 'YYYY')::int + 1)::text
  end
$$;

-- TAHUN AJARAN AKTIF di Pengaturan, bentuk baku (null bila belum diisi)
create or replace function public.spmb_tahun_aktif()
returns text
language sql stable security definer
set search_path = public
as $$
  select spmb_tahun_dari(year::text) from spmb_settings
   where id = 1 and year::text ~ '\d{4}'
$$;

-- Pembuat nomor otomatis (nama berawalan "zz" supaya berjalan TERAKHIR
-- dan menimpa nomor lama apa pun yang dibuat trigger/default sebelumnya)
create or replace function public.spmb_regno_per_jurusan()
returns trigger
language plpgsql security definer
set search_path = public
as $$
declare k text; t text; n integer;
begin
  k := spmb_kode_jurusan(spmb_jurusan_dari(NEW.data));
  -- tahun = tahun ajaran aktif; cadangan: tahun ajaran milik pendaftar
  t := coalesce(spmb_tahun_aktif(), spmb_tahun_dari(NEW.year::text));
  insert into spmb_regno_counter (kode, terakhir) values (k || '-' || t, 1)
  on conflict (kode) do update set terakhir = spmb_regno_counter.terakhir + 1
  returning terakhir into n;
  NEW.reg_no := 'SPMB-' || k || '-' || t || '-' || lpad(n::text, 3, '0');
  return NEW;
end $$;

drop trigger if exists zz_spmb_regno_per_jurusan on public.spmb_submissions;
create trigger zz_spmb_regno_per_jurusan
  before insert on public.spmb_submissions
  for each row execute function public.spmb_regno_per_jurusan();

-- ---------- 3. Reset nomor (dipakai tombol "Reset Nomor Pendaftaran") ----------
drop function if exists public.spmb_reset_regno(text, boolean);
create or replace function public.spmb_reset_regno(p_pass text, p_hapus boolean)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare n int := 0;
begin
  perform spmb_require('admin', p_pass);
  if p_hapus then
    delete from spmb_submissions;
    get diagnostics n = row_count;
    delete from spmb_regno_counter;
    return jsonb_build_object('nomor_berikutnya', 1, 'dihapus', n);
  end if;
  -- data dipertahankan: tiap jurusan melanjutkan angka tertinggi yang ada
  delete from spmb_regno_counter;
  insert into spmb_regno_counter (kode, terakhir)
  select split_part(reg_no, '-', 2) || '-' || split_part(reg_no, '-', 3),
         max(substring(reg_no from '(\d+)$')::int)
    from spmb_submissions
   where reg_no ~ '^SPMB-[^-]+-\d{4}/\d{4}-\d+$'
   group by 1;
  return jsonb_build_object('nomor_berikutnya', 'lanjut per jurusan', 'dihapus', 0);
end $$;
revoke all on function public.spmb_reset_regno(text, boolean) from public, anon, authenticated;
grant execute on function public.spmb_reset_regno(text, boolean) to anon, authenticated;

-- ---------- 4. Penomoran ULANG pendaftar yang sudah ada ----------
-- Urut berdasarkan waktu daftar, per jurusan. Tahun memakai tahun ajaran
-- aktif (2027/2028); bila belum diisi memakai Tahun Ajaran pendaftar sendiri.
-- Yang sudah dicabut/keluar tetap ikut dinomori supaya tidak ada nomor ganda.
with dasar as (
  select id, created_at,
         spmb_kode_jurusan(spmb_jurusan_dari(data)) as k,
         coalesce(spmb_tahun_aktif(), spmb_tahun_dari(year::text)) as t
    from spmb_submissions
), urut as (
  select id, k, t,
         row_number() over (partition by k, t order by created_at, id) as n
    from dasar
)
update spmb_submissions s
   set reg_no_lama = coalesce(s.reg_no_lama, s.reg_no),
       reg_no      = 'SPMB-' || u.k || '-' || u.t || '-' || lpad(u.n::text, 3, '0')
  from urut u
 where s.id = u.id;

-- Sinkronkan penghitung dengan data yang baru dinomori
delete from spmb_regno_counter;
insert into spmb_regno_counter (kode, terakhir)
select split_part(reg_no, '-', 2) || '-' || split_part(reg_no, '-', 3), count(*)
  from spmb_submissions
 where reg_no ~ '^SPMB-[^-]+-\d{4}/\d{4}-\d+$'
 group by 1;

-- ---------- Cek hasil ----------
select reg_no_lama as nomor_lama, reg_no as nomor_baru,
       data->>'nama' as nama, spmb_jurusan_dari(data) as jurusan, year as tahun_ajaran
  from spmb_submissions
 order by reg_no;
