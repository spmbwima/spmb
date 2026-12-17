-- =========================================================
-- REKAP KUNJUNGAN PER GURU/STAF (tab "Kunjungan Guru" di portal Kepala Sekolah, hanya lihat)
-- Prasyarat: setup_pengeluaran_reimburse.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
-- Dapat dibaca Admin (sandi) atau tiket SSO Kepala Sekolah. Rupiah = nominal reimburse yang SUDAH DIBAYAR.
-- =========================================================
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
      select v.pkey, v.tgl, (r.dibayar_at is not null) as dibayar, coalesce(r.nominal, 0) as nominal
      from (select distinct pkey, tgl from v) v
      left join spmb_reimburse_kunjungan r on r.petugas_key = v.pkey and r.tanggal = v.tgl
    ), rb as (
      select pkey, count(*) as hari, count(*) filter (where dibayar) as hari_dibayar,
             sum(case when dibayar then nominal else 0 end) as rupiah
      from hr group by pkey
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'nama', p.nama, 'peran', p.peran, 'kunjungan', p.kunjungan, 'target_unik', p.target_unik,
             'fix', p.fix, 'ragu', p.ragu, 'tidak_berminat', p.tidak_berminat, 'belum', p.belum,
             'reimburse', b.hari, 'reimburse_dibayar', b.hari_dibayar, 'rupiah', b.rupiah)
           order by p.kunjungan desc, p.nama), '[]'::jsonb)
    from per p join rb b on b.pkey = p.pkey
  );
end $$;

revoke all on function public.spmb_rekap_kunjungan_guru(text) from public;
grant execute on function public.spmb_rekap_kunjungan_guru(text) to anon, authenticated, service_role;
notify pgrst, 'reload schema';
