-- =========================================================
-- REIMBURSE TRANSPORT KUNJUNGAN (Admin Keuangan > Data Kunjungan Target)
-- Prasyarat: setup_target_kunjungan.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- Konsep: reimburse dihitung PER PETUGAS PER TANGGAL (WIB).
--   * Petugas mengunjungi 3 target pada tanggal yang sama  -> 1 reimburse.
--   * Petugas berkunjung pada 3 tanggal berbeda dalam sepekan -> 3 reimburse.
-- Tabel ini hanya menyimpan yang SUDAH DIBAYAR; yang tidak ada barisnya = belum dibayar.
-- Hanya sandi ADMIN (Admin Keuangan) yang boleh menandai dibayar / membatalkan.
-- Satu petugas bisa tercatat sebagai guru (rapor_g_) maupun panitia (rapor_p_):
-- kuncinya disatukan dengan membuang awalan tersebut.
-- =========================================================

create table if not exists public.spmb_reimburse_kunjungan (
  petugas_key  text not null,        -- id akun (tanpa awalan rapor_g_/rapor_p_) atau 'n:<nama>' bila tanpa id
  tanggal      date not null,        -- tanggal kunjungan (WIB)
  petugas_nama text,
  dibayar_at   timestamptz not null default now(),
  catatan      text,
  primary key (petugas_key, tanggal)
);
alter table public.spmb_reimburse_kunjungan enable row level security;   -- tanpa policy = tidak bisa diakses API publik
revoke all on public.spmb_reimburse_kunjungan from anon, authenticated;

-- ---------- Daftar reimburse yang sudah dibayar ----------
create or replace function public.spmb_reimburse_list(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require('admin', p_pass);
  return (select coalesce(jsonb_agg(jsonb_build_object(
            'petugas_key', r.petugas_key, 'tanggal', r.tanggal, 'petugas_nama', r.petugas_nama,
            'dibayar_at', r.dibayar_at, 'catatan', r.catatan) order by r.tanggal desc), '[]'::jsonb)
          from spmb_reimburse_kunjungan r);
end $$;

-- ---------- Tandai dibayar / batalkan (bisa banyak tanggal sekaligus) ----------
-- p_items: [{"key":"...","tanggal":"2026-12-17","nama":"Nama Petugas"}, ...]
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
      insert into spmb_reimburse_kunjungan(petugas_key, tanggal, petugas_nama, catatan)
      values (left(it->>'key', 200), (it->>'tanggal')::date, left(it->>'nama', 150), left(p_catatan, 300))
      on conflict (petugas_key, tanggal) do nothing;
    else
      delete from spmb_reimburse_kunjungan
      where petugas_key = it->>'key' and tanggal = (it->>'tanggal')::date;
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'diproses', n);
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'spmb_reimburse_list(text)',
    'spmb_reimburse_set(text,jsonb,boolean,text)'
  ] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated, service_role', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
