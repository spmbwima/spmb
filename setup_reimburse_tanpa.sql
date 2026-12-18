-- =========================================================
-- TANPA REIMBURSE (Admin Keuangan > Reimburse Kunjungan)
-- Prasyarat: setup_reimburse_kunjungan.sql dan setup_pengeluaran_reimburse.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- Status ketiga selain "Sudah Dibayar" / "Belum Dibayar":
--   TANPA REIMBURSE = untuk target yang datang sendiri / mendaftar lewat murid,
--   sehingga petugas tidak perlu diganti transportnya.
-- Berlaku per petugas per tanggal (sama seperti status dibayar).
-- Baris "tanpa reimburse" tidak dihitung sebagai belum dibayar, nominalnya dikosongkan
-- dan tidak masuk rupiah keluar. Alasan disimpan di kolom tanpa_alasan.
-- Bila setup_reimburse_kunjungan.sql / setup_pengeluaran_reimburse.sql /
-- setup_rekap_kunjungan_guru.sql dijalankan ulang, jalankan file ini sekali lagi.
-- =========================================================

alter table public.spmb_reimburse_kunjungan add column if not exists tanpa boolean not null default false;
alter table public.spmb_reimburse_kunjungan add column if not exists tanpa_alasan text;

-- ---------- Daftar (nominal + status + tanpa reimburse) ----------
create or replace function public.spmb_reimburse_list(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require('admin', p_pass);
  return (select coalesce(jsonb_agg(jsonb_build_object(
            'petugas_key', r.petugas_key, 'tanggal', r.tanggal, 'petugas_nama', r.petugas_nama,
            'dibayar_at', r.dibayar_at, 'catatan', r.catatan, 'nominal', r.nominal,
            'tanpa', r.tanpa, 'tanpa_alasan', r.tanpa_alasan) order by r.tanggal desc), '[]'::jsonb)
          from spmb_reimburse_kunjungan r);
end $$;

-- ---------- Tandai dibayar / batalkan (menandai dibayar otomatis mencabut status tanpa reimburse) ----------
create or replace function public.spmb_reimburse_set(p_pass text, p_items jsonb, p_dibayar boolean, p_catatan text default null)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare it jsonb; n int := 0;
begin
  perform spmb_require('admin', p_pass);
  if p_items is null or jsonb_typeof(p_items) <> 'array' then raise exception 'Data reimburse tidak valid'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    if coalesce(it->>'key', '') = '' or coalesce(it->>'tanggal', '') = '' then continue; end if;
    if p_dibayar then
      insert into spmb_reimburse_kunjungan(petugas_key, tanggal, petugas_nama, dibayar_at, catatan)
      values (left(it->>'key', 200), (it->>'tanggal')::date, left(it->>'nama', 150), now(), left(p_catatan, 300))
      on conflict (petugas_key, tanggal) do update
        set dibayar_at = coalesce(spmb_reimburse_kunjungan.dibayar_at, now()),
            tanpa = false, tanpa_alasan = null;
    else
      update spmb_reimburse_kunjungan set dibayar_at = null
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date;
      delete from spmb_reimburse_kunjungan
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date
         and dibayar_at is null and nominal is null and not tanpa;
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'diproses', n);
end $$;

-- ---------- Isi nominal (baris tanpa reimburse tidak boleh bernominal) ----------
create or replace function public.spmb_reimburse_nominal_set(p_pass text, p_items jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare it jsonb; n int := 0; nom bigint;
begin
  perform spmb_require('admin', p_pass);
  if p_items is null or jsonb_typeof(p_items) <> 'array' then raise exception 'Data nominal tidak valid'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    if coalesce(it->>'key', '') = '' or coalesce(it->>'tanggal', '') = '' then continue; end if;
    nom := case when coalesce(it->>'nominal', '') = '' then null else greatest(0, (it->>'nominal')::numeric)::bigint end;
    if nom is null then
      update spmb_reimburse_kunjungan set nominal = null
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date;
      delete from spmb_reimburse_kunjungan
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date
         and dibayar_at is null and nominal is null and not tanpa;
    else
      insert into spmb_reimburse_kunjungan(petugas_key, tanggal, petugas_nama, dibayar_at, nominal)
      values (left(it->>'key', 200), (it->>'tanggal')::date, left(it->>'nama', 150), null, nom)
      on conflict (petugas_key, tanggal) do update
        set nominal = excluded.nominal
        where not spmb_reimburse_kunjungan.tanpa;
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'diproses', n);
end $$;

-- ---------- Tandai TANPA REIMBURSE / batalkan (bisa banyak baris sekaligus) ----------
-- p_items: [{"key":"...","tanggal":"2026-12-17","nama":"Nama Petugas"}, ...]
-- p_tanpa = true : status dibayar & nominal dikosongkan, alasan disimpan
-- p_tanpa = false: status tanpa reimburse dicabut (kembali "Belum Dibayar")
create or replace function public.spmb_reimburse_tanpa_set(p_pass text, p_items jsonb, p_tanpa boolean, p_alasan text default null)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare it jsonb; n int := 0;
begin
  perform spmb_require('admin', p_pass);
  if p_items is null or jsonb_typeof(p_items) <> 'array' then raise exception 'Data reimburse tidak valid'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    if coalesce(it->>'key', '') = '' or coalesce(it->>'tanggal', '') = '' then continue; end if;
    if p_tanpa then
      insert into spmb_reimburse_kunjungan(petugas_key, tanggal, petugas_nama, dibayar_at, nominal, tanpa, tanpa_alasan)
      values (left(it->>'key', 200), (it->>'tanggal')::date, left(it->>'nama', 150), null, null, true, left(nullif(trim(coalesce(p_alasan, '')), ''), 100))
      on conflict (petugas_key, tanggal) do update
        set dibayar_at = null, nominal = null, tanpa = true,
            tanpa_alasan = left(nullif(trim(coalesce(p_alasan, '')), ''), 100);
    else
      update spmb_reimburse_kunjungan set tanpa = false, tanpa_alasan = null
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date;
      delete from spmb_reimburse_kunjungan
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date
         and dibayar_at is null and nominal is null and not tanpa;
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'diproses', n);
end $$;

-- ---------- Riwayat Kunjungan: tambah kolom reimburse_tanpa + alasannya (hanya baca) ----------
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
               'kecamatan', to_jsonb(t)->>'kecamatan',
               'reimburse_dibayar_at', r.dibayar_at,
               'reimburse_tanpa', coalesce(r.tanpa, false),
               'reimburse_tanpa_alasan', r.tanpa_alasan)
             order by k.visited_at desc), '[]'::jsonb)
    from spmb_target_kunjungan k
    join spmb_target t on t.id = k.target_id
    left join spmb_reimburse_kunjungan r
      on r.petugas_key = coalesce(nullif(regexp_replace(coalesce(k.akun_id, ''), '^rapor_[gp]_', ''), ''), 'n:' || k.akun_nama)
     and r.tanggal = (k.visited_at at time zone 'Asia/Jakarta')::date
    where milik is null or regexp_replace(k.akun_id, '^rapor_[gp]_', '') = milik
  );
end $$;

-- ---------- Rekap Kepala Sekolah: hari tanpa reimburse tidak dihitung sebagai reimburse ----------
create or replace function public.spmb_rekap_kunjungan_guru(p_pass text)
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
      select k.status, k.target_id, k.akun_nama, k.akun_peran,
             coalesce(nullif(regexp_replace(coalesce(k.akun_id, ''), '^rapor_[gp]_', ''), ''), 'n:' || k.akun_nama) as pkey,
             (k.visited_at at time zone 'Asia/Jakarta')::date as tgl
      from spmb_target_kunjungan k
    ), per as (
      select pkey, max(akun_nama) as nama, max(akun_peran) as peran,
             count(*) as kunjungan,
             count(distinct target_id) as target_unik,
             count(*) filter (where status = 'fix') as fix,
             count(*) filter (where status = 'ragu') as ragu,
             count(*) filter (where status = 'tidak_berminat') as tidak_berminat,
             count(*) filter (where status is null or status not in ('fix','ragu','tidak_berminat')) as belum
      from v group by pkey
    ), hr as (
      select v.pkey, v.tgl, (r.dibayar_at is not null) as dibayar, coalesce(r.nominal, 0) as nominal,
             coalesce(r.tanpa, false) as tanpa
      from (select distinct pkey, tgl from v) v
      left join spmb_reimburse_kunjungan r on r.petugas_key = v.pkey and r.tanggal = v.tgl
    ), rb as (
      select pkey, count(*) filter (where not tanpa) as hari,
             count(*) filter (where tanpa) as hari_tanpa,
             count(*) filter (where dibayar) as hari_dibayar,
             sum(case when dibayar then nominal else 0 end) as rupiah
      from hr group by pkey
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'nama', p.nama, 'peran', p.peran, 'kunjungan', p.kunjungan, 'target_unik', p.target_unik,
             'fix', p.fix, 'ragu', p.ragu, 'tidak_berminat', p.tidak_berminat, 'belum', p.belum,
             'reimburse', b.hari, 'reimburse_tanpa', b.hari_tanpa,
             'reimburse_dibayar', b.hari_dibayar, 'rupiah', b.rupiah)
           order by p.kunjungan desc, p.nama), '[]'::jsonb)
    from per p join rb b on b.pkey = p.pkey
  );
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'spmb_reimburse_list(text)',
    'spmb_reimburse_set(text,jsonb,boolean,text)',
    'spmb_reimburse_nominal_set(text,jsonb)',
    'spmb_reimburse_tanpa_set(text,jsonb,boolean,text)',
    'spmb_riwayat_kunjungan(text)',
    'spmb_rekap_kunjungan_guru(text)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated, service_role', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
