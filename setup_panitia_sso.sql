-- =========================================================
-- PANITIA MASUK OTOMATIS DARI PDP (tanpa kata sandi panitia)
-- Prasyarat: setup_keamanan.sql dan setup_sso_pdp.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
-- Urutan: 1) SQL ini  2) deploy ulang Edge Function login-sso-pdp  3) upload index.html
--
-- spmb_require(level 'panitia') kini menerima:
--   - kata sandi panitia / admin (seperti sebelumnya), ATAU
--   - tiket SSO PDP berperan 'panitia' (guru/staf yang ditugasi di PDP).
-- Level 'admin' TIDAK menerima tiket SSO: Admin tetap login manual.
-- =========================================================
create or replace function public.spmb_require(p_level text, p_pass text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare ok boolean;
begin
  if p_level = 'admin' then
    select exists (select 1 from spmb_auth where role = 'admin'
                   and pass_hash = crypt(coalesce(p_pass,''), pass_hash)) into ok;
  elsif left(coalesce(p_pass, ''), 4) = 'sso.' then
    -- tiket PDP: hanya sah untuk level panitia, dan hanya bila berperan 'panitia'
    ok := spmb_sso_claims(p_pass, 'panitia') is not null;
  else  -- level 'panitia': sandi panitia ATAU admin diterima
    select exists (select 1 from spmb_auth where role in ('admin','panitia')
                   and pass_hash = crypt(coalesce(p_pass,''), pass_hash)) into ok;
  end if;
  if not ok then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (sandi salah)' using errcode = '42501';
  end if;
end $$;
revoke all on function public.spmb_require(text, text) from public, anon, authenticated;

notify pgrst, 'reload schema';
