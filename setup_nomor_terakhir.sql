-- =========================================================
-- NOMOR PENDAFTARAN GENERIK: SPMB-<TAHUN AJARAN>-<URUT 3 digit>
--   contoh: SPMB-2027/2028-001, SPMB-2027/2028-002, ...
-- Satu urutan untuk semua jurusan (tidak dibedakan jurusan).
-- Prasyarat: setup_nomor_per_jurusan.sql sudah pernah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
--
-- Aturan nomor baru = nomor tertinggi yang MASIH ADA pada tahun ajaran itu + 1:
--   * Pendaftar DIHAPUS -> barisnya hilang; bila itu nomor terakhir, nomornya dipakai lagi.
--       (ada 001-004, 004 dihapus, pendaftar baru = 004)
--   * Pendaftar CABUT BERKAS/KELUAR -> baris tetap ada (hanya diberi tanda),
--       nomornya tetap terpakai, nomor berikutnya melanjutkan.
--       (ada 001-004, 004 cabut berkas, pendaftar baru = 005)
--   * Bila yang dihapus nomor di TENGAH, nomor baru tetap lanjut dari yang tertinggi
--       (tidak mengisi lubang) agar nomor tidak berpindah ke orang lain.
--   * Nomor lama berformat SPMB-ANM-2027/2028-001 ikut dihitung (angka urut di
--       belakangnya), jadi tidak mungkin ada nomor ganda. Penomoran ulang data lama
--       ke format baru bersifat OPSIONAL: lihat bagian 3 di bawah.
-- =========================================================

-- ---------- 1. Pembuat nomor otomatis ----------
create or replace function public.spmb_regno_per_jurusan()
returns trigger
language plpgsql security definer
set search_path = public
as $$
declare t text; n integer;
begin
  t := coalesce(spmb_tahun_aktif(), spmb_tahun_dari(NEW.year::text));
  -- kunci per tahun ajaran agar dua pendaftar bersamaan tidak mendapat nomor sama
  perform pg_advisory_xact_lock(hashtext('SPMB-' || t));
  select coalesce(max(substring(reg_no from '(\d+)$')::int), 0) + 1
    into n
    from spmb_submissions
   where reg_no like '%-' || t || '-%'
     and reg_no ~ '-\d+$';
  NEW.reg_no := 'SPMB-' || t || '-' || lpad(n::text, 3, '0');
  return NEW;
end $$;

-- ---------- 2. Tombol "Reset Nomor Pendaftaran" ----------
drop function if exists public.spmb_reset_regno(text, boolean);
create or replace function public.spmb_reset_regno(p_pass text, p_hapus boolean)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare n int := 0; t text; nxt int;
begin
  perform spmb_require('admin', p_pass);
  if p_hapus then
    delete from spmb_submissions;
    get diagnostics n = row_count;
    delete from spmb_regno_counter;
    return jsonb_build_object('nomor_berikutnya', 1, 'dihapus', n);
  end if;
  t := coalesce(spmb_tahun_aktif(), to_char(now(), 'YYYY') || '/' || (to_char(now(), 'YYYY')::int + 1)::text);
  select coalesce(max(substring(reg_no from '(\d+)$')::int), 0) + 1 into nxt
    from spmb_submissions where reg_no like '%-' || t || '-%' and reg_no ~ '-\d+$';
  return jsonb_build_object('nomor_berikutnya', nxt, 'dihapus', 0);
end $$;
revoke all on function public.spmb_reset_regno(text, boolean) from public, anon, authenticated;
grant execute on function public.spmb_reset_regno(text, boolean) to anon, authenticated;

-- ---------- 3. OPSIONAL: nomori ulang pendaftar lama ke format baru ----------
-- Hapus tanda "--" di depan blok di bawah HANYA bila ingin semua nomor lama
-- (SPMB-ANM-..., SPMB-TO-...) diganti jadi SPMB-2027/2028-001, 002, ... urut waktu daftar.
-- Nomor lama disimpan di kolom reg_no_lama. Awas: nomor yang sudah dibagikan ke
-- orang tua/siswa akan berubah.
--
-- update public.spmb_submissions set reg_no_lama = coalesce(reg_no_lama, reg_no), reg_no = 'TMP-' || id::text;
-- with dasar as (
--   select id, coalesce(spmb_tahun_aktif(), spmb_tahun_dari(year::text)) as t,
--          row_number() over (partition by coalesce(spmb_tahun_aktif(), spmb_tahun_dari(year::text))
--                             order by created_at, id) as n
--     from spmb_submissions
-- )
-- update public.spmb_submissions s
--    set reg_no = 'SPMB-' || d.t || '-' || lpad(d.n::text, 3, '0')
--   from dasar d where s.id = d.id;

notify pgrst, 'reload schema';
