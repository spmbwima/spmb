-- =========================================================
-- PENGELUARAN LAIN (Admin Keuangan > Pengeluaran > Tambah Pengeluaran)
-- Prasyarat: setup_pengeluaran_reimburse.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- Admin mencatat pengeluaran di luar reimburse kunjungan: tanggal, nama guru/staf,
-- keperluan, nominal. Tabel Pengeluaran menampilkannya di kolom "Uraian Pengeluaran"
-- bersama baris reimburse per minggu. Hanya Admin yang bisa menambah/menghapus;
-- Kepala Sekolah (tiket SSO) hanya bisa melihat.
-- =========================================================

create table if not exists public.spmb_pengeluaran_lain (
  id           uuid primary key default gen_random_uuid(),
  tanggal      date not null,
  petugas_nama text not null,
  keperluan    text not null,
  nominal      bigint not null check (nominal > 0),
  created_at   timestamptz not null default now()
);
create index if not exists spmb_pengeluaran_lain_tgl_idx on public.spmb_pengeluaran_lain (tanggal desc);
alter table public.spmb_pengeluaran_lain enable row level security;   -- tanpa policy = tidak bisa diakses API publik
revoke all on public.spmb_pengeluaran_lain from anon, authenticated;

-- ---------- Daftar pengeluaran: reimburse per minggu + pengeluaran lain ----------
create or replace function public.spmb_pengeluaran(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  if left(coalesce(p_pass, ''), 4) = 'sso.' then
    if spmb_sso_claims(p_pass, 'ks') is null then
      perform pg_sleep(0.5);
      raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
    end if;
  else
    perform spmb_require('admin', p_pass);
  end if;

  return (
    with v as (
      select k.status,
             coalesce(nullif(regexp_replace(coalesce(k.akun_id, ''), '^rapor_[gp]_', ''), ''), 'n:' || k.akun_nama) as pkey,
             (k.visited_at at time zone 'Asia/Jakarta')::date as tgl
      from spmb_target_kunjungan k
    ), h as (
      select pkey, tgl, count(*) as kunjungan, count(*) filter (where status = 'fix') as fix
      from v group by pkey, tgl
    ), j as (
      select date_trunc('week', h.tgl::timestamp)::date as minggu, h.kunjungan, h.fix,
             case when r.dibayar_at is not null then coalesce(r.nominal, 0) else 0 end as rp
      from h left join spmb_reimburse_kunjungan r on r.petugas_key = h.pkey and r.tanggal = h.tgl
    ), rb as (
      select minggu, sum(kunjungan)::bigint as kj, sum(fix)::bigint as fx, sum(rp)::bigint as rp
      from j group by minggu
    ), semua as (
      select 'reimburse'::text as jenis, null::text as id, minggu as tgl, kj, fx, rp,
             null::text as nama, null::text as keperluan from rb
      union all
      select 'lain'::text, l.id::text, l.tanggal, null::bigint, null::bigint, l.nominal,
             l.petugas_nama, l.keperluan from spmb_pengeluaran_lain l
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'jenis', s.jenis, 'id', s.id, 'tgl', s.tgl, 'minggu', s.tgl,
             'kunjungan', s.kj, 'fix', s.fx, 'rupiah', s.rp, 'nama', s.nama, 'keperluan', s.keperluan)
           order by s.tgl desc, s.jenis), '[]'::jsonb)
    from semua s
  );
end $$;

-- ---------- Tambah pengeluaran (Admin) ----------
create or replace function public.spmb_pengeluaran_add(p_pass text, p_row jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare r spmb_pengeluaran_lain; tg date; nom bigint;
begin
  perform spmb_require('admin', p_pass);
  if p_row is null or jsonb_typeof(p_row) <> 'object' then raise exception 'Data tidak valid'; end if;
  begin tg := (p_row->>'tanggal')::date; exception when others then raise exception 'Tanggal tidak valid'; end;
  if tg is null then raise exception 'Tanggal wajib diisi'; end if;
  if coalesce(trim(p_row->>'nama'), '') = '' then raise exception 'Nama guru/staf wajib diisi'; end if;
  if coalesce(trim(p_row->>'keperluan'), '') = '' then raise exception 'Keperluan wajib diisi'; end if;
  begin nom := (p_row->>'nominal')::bigint; exception when others then raise exception 'Nominal tidak valid'; end;
  if nom is null or nom <= 0 then raise exception 'Nominal harus lebih dari 0'; end if;

  insert into spmb_pengeluaran_lain(tanggal, petugas_nama, keperluan, nominal)
  values (tg, left(trim(p_row->>'nama'), 150), left(trim(p_row->>'keperluan'), 300), nom)
  returning * into r;
  return to_jsonb(r);
end $$;

-- ---------- Hapus pengeluaran lain (Admin) ----------
create or replace function public.spmb_pengeluaran_delete(p_pass text, p_id text)
returns boolean
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require('admin', p_pass);
  delete from spmb_pengeluaran_lain where id::text = p_id;
  return found;
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'spmb_pengeluaran(text)',
    'spmb_pengeluaran_add(text,jsonb)',
    'spmb_pengeluaran_delete(text,text)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated, service_role', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
