-- =========================================================
-- NOMINAL REIMBURSE + TAB PENGELUARAN (Admin Keuangan) + tampilan Kepala Sekolah (hanya lihat)
-- Prasyarat: setup_reimburse_kunjungan.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- * Kolom nominal (rupiah) per reimburse (petugas + tanggal) diisi Admin Keuangan.
-- * Baris di spmb_reimburse_kunjungan kini bisa berisi nominal saja (dibayar_at kosong = belum dibayar).
-- * Pengeluaran per minggu (Senin-Minggu, WIB): jumlah kunjungan, jumlah fix, rupiah keluar
--   (rupiah keluar = total nominal reimburse yang berstatus SUDAH DIBAYAR).
-- =========================================================

alter table public.spmb_reimburse_kunjungan add column if not exists nominal bigint;
alter table public.spmb_reimburse_kunjungan alter column dibayar_at drop not null;
alter table public.spmb_reimburse_kunjungan alter column dibayar_at drop default;

-- ---------- Daftar (nominal + status) ----------
create or replace function public.spmb_reimburse_list(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require('admin', p_pass);
  return (select coalesce(jsonb_agg(jsonb_build_object(
            'petugas_key', r.petugas_key, 'tanggal', r.tanggal, 'petugas_nama', r.petugas_nama,
            'dibayar_at', r.dibayar_at, 'catatan', r.catatan, 'nominal', r.nominal) order by r.tanggal desc), '[]'::jsonb)
          from spmb_reimburse_kunjungan r);
end $$;

-- ---------- Tandai dibayar / batalkan (nominal tetap tersimpan saat dibatalkan) ----------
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
        set dibayar_at = coalesce(spmb_reimburse_kunjungan.dibayar_at, now());
    else
      update spmb_reimburse_kunjungan set dibayar_at = null
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date;
      delete from spmb_reimburse_kunjungan
       where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date
         and dibayar_at is null and nominal is null;
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'diproses', n);
end $$;

-- ---------- Isi nominal (bisa banyak baris) ----------
-- p_items: [{"key":"...","tanggal":"2026-12-17","nama":"Nama","nominal":20000}, ...]  (nominal null = hapus)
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
         and dibayar_at is null and nominal is null;
    else
      insert into spmb_reimburse_kunjungan(petugas_key, tanggal, petugas_nama, dibayar_at, nominal)
      values (left(it->>'key', 200), (it->>'tanggal')::date, left(it->>'nama', 150), null, nom)
      on conflict (petugas_key, tanggal) do update set nominal = excluded.nominal;
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'diproses', n);
end $$;

-- ---------- Pengeluaran per minggu (Admin atau tiket SSO Kepala Sekolah; hanya baca) ----------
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
    )
    select coalesce(jsonb_agg(jsonb_build_object('minggu', t.minggu, 'kunjungan', t.kj, 'fix', t.fx, 'rupiah', t.rp)
                              order by t.minggu desc), '[]'::jsonb)
    from (select minggu, sum(kunjungan) as kj, sum(fix) as fx, sum(rp) as rp from j group by minggu) t
  );
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'spmb_reimburse_list(text)',
    'spmb_reimburse_set(text,jsonb,boolean,text)',
    'spmb_reimburse_nominal_set(text,jsonb)',
    'spmb_pengeluaran(text)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated, service_role', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
