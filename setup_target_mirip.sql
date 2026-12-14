-- =========================================================
-- MINIMAL TARGET SISWA + DETEKSI TARGET BERPOTENSI SAMA
-- Prasyarat: setup_auth.sql, setup_keamanan.sql, setup_portal_siswa.sql,
--            setup_sso_pdp.sql sudah dijalankan.
-- Jalankan SEKALI di Supabase SPMB > SQL Editor. Aman dijalankan ulang.
-- Catatan: bila setup_portal_siswa.sql / setup_sso_pdp.sql dijalankan ulang,
-- jalankan lagi berkas ini (fungsinya akan tertimpa versi lama).
--
-- Berpotensi sama = tahun ajaran sama DAN sekolah sama DAN desa sama DAN
-- nama mirip. RT/RW tidak ikut diperiksa. Hanya penanda: data tetap tersimpan.
-- Nama dianggap mirip bila:
--   (a) semua kata pada nama yang lebih pendek ada di nama yang lebih panjang
--       (Rizki ~ Rizki Amar, Nur Aisyah ~ Siti Nur Aisyah), ATAU
--   (b) minimal 2 kata sama DAN sedikitnya satu di antaranya bukan kata umum
--       (Ahmad Fauzi ~ Fauzi Ahmad Rizky).
-- Satu kata yang sama saja TIDAK cukup: Candra Saputra tidak mirip Tri Bagus Saputra.
-- Daftar kata umum ada di spmb_kata_umum() di bawah; boleh ditambah/dikurangi.
--
-- PENANDA "SUDAH MENDAFTAR": tiap target dicocokkan dengan pendaftar (spmb_submissions)
-- tahun ajaran yang sama. Syarat dasar: asal sekolah sama DAN nama mirip (aturan di atas).
--   kuat    = nama sama persis (susunan kata sama), ATAU nama mirip dengan minimal 2 kata
--             DAN nama desa target tertulis pada alamat pendaftar.
--   mungkin = nama mirip + sekolah sama, tetapi desa tidak cocok / alamat tidak memuat desa.
-- Pendaftar yang sudah cabut berkas tetap ditampilkan dengan status "cabut".
-- Dibaca dari kolom formulir: nama, asal_sekolah, dan desa (bila ada) atau alamat.
-- Bila id kolom di Form Builder diganti, sesuaikan di CTE "d" pada spmb_target_plus.
-- =========================================================

-- ---------- 1. Minimal jumlah target ----------
alter table public.spmb_settings add column if not exists target_min int not null default 0;

create or replace function public.spmb_set_target_min(p_pass text, p_min int)
returns int
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require('admin', p_pass);
  if p_min is null or p_min < 0 or p_min > 300 then raise exception 'Minimal target harus 0 sampai 300'; end if;
  update spmb_settings set target_min = p_min where id = 1;
  return p_min;
end $$;
revoke all on function public.spmb_set_target_min(text, int) from public;
grant execute on function public.spmb_set_target_min(text, int) to anon, authenticated, service_role;

-- Kolom Dusun / Grumbul (data lama dibiarkan kosong)
alter table public.spmb_target add column if not exists dusun text;

-- ---------- 2. Penyeragaman tulisan ----------
-- "SMP N 1 TAMBAK" = "SMPN 1 Tambak" = "SMP Negeri 1 Tambak"
create or replace function public.spmb_kunci_sekolah(s text)
returns text language sql immutable as $$
  select regexp_replace(regexp_replace(lower(coalesce(s,'')), '\mnegeri\M', 'n', 'g'), '[^a-z0-9]', '', 'g');
$$;

-- "Desa Watu Agung" = "WATUAGUNG"
create or replace function public.spmb_kunci_desa(s text)
returns text language sql immutable as $$
  select regexp_replace(regexp_replace(lower(coalesce(s,'')), '^\s*(desa|ds\.?|kelurahan|kel\.?)\s+', ''), '[^a-z0-9]', '', 'g');
$$;

-- Teks bebas (mis. alamat) dijadikan huruf kecil tanpa spasi/tanda baca
create or replace function public.spmb_kunci_teks(s text)
returns text language sql immutable as $$
  select regexp_replace(lower(coalesce(s,'')), '[^a-z0-9]', '', 'g');
$$;

-- Kata-kata pada nama (inisial satu huruf diabaikan; tanda petik dihapus: Nur'aini = Nuraini)
create or replace function public.spmb_kata_nama(s text)
returns text[] language sql immutable as $$
  select coalesce(array_agg(k), '{}'::text[])
  from regexp_split_to_table(regexp_replace(lower(coalesce(s,'')), '[''’`]', '', 'g'), '[^a-z0-9]+') k
  where length(k) > 1;
$$;

-- Kata yang sangat umum dipakai sebagai nama (tidak cukup sebagai bukti kesamaan).
create or replace function public.spmb_kata_umum()
returns text[] language sql immutable as $$
  select array['muhammad','muh','moh','mohamad','mohammad','ahmad','nur','putra','putri',
               'saputra','saputri','wati','ningsih','dwi','tri','eka','siti'];
$$;

-- Aturan kemiripan dua nama (masukan: hasil spmb_kata_nama)
create or replace function public.spmb_nama_mirip(a text[], b text[])
returns boolean language sql immutable as $$
  select coalesce(
    cardinality(a) > 0 and cardinality(b) > 0 and (
      a <@ b or b <@ a
      or coalesce((select count(*) >= 2 and bool_or(not (x = any(public.spmb_kata_umum())))
                   from (select unnest(a) as x intersect select unnest(b)) s), false)
    ), false);
$$;

-- ---------- 3. Baris target + daftar yang mirip (internal) ----------
create or replace function public.spmb_target_plus(p_ids uuid[])
returns jsonb
language sql security definer
set search_path = public, extensions
as $$
  with recursive k as (
    select t.*, spmb_kunci_sekolah(t.sekolah) as ks, spmb_kunci_desa(t.desa) as kd, spmb_kata_nama(t.nama) as kn
    from spmb_target t
  ),
  e as (   -- pasangan yang mirip langsung
    select a.id as dari, b.id as ke
    from k a
    join k b on b.id <> a.id and b.year is not distinct from a.year
            and b.ks = a.ks and b.kd = a.kd and spmb_nama_mirip(a.kn, b.kn)
    where a.ks <> '' and a.kd <> ''
  ),
  d as (   -- pendaftar (data formulir): nama, asal_sekolah, desa/alamat
    select s.created_at, s.data->>'nama' as nama, s.year::text as y,
           spmb_kata_nama(s.data->>'nama') as kn,
           spmb_kunci_sekolah(s.data->>'asal_sekolah') as ks,
           spmb_kunci_teks(coalesce(s.data->>'desa','') || ' ' || coalesce(s.data->>'alamat','')) as ka,
           case when coalesce(s.withdrawn, false) then 'cabut'
                when coalesce(s.verified, false) then 'terverifikasi' else 'pending' end as status
    from spmb_submissions s
    where coalesce(s.data->>'nama','') <> ''
  ),
  sd as (  -- target yang kemungkinan sudah mendaftar
    select x.id, jsonb_agg(jsonb_build_object(
             'nama', x.dnama, 'tingkat', x.tingkat, 'tanggal', x.tgl, 'status', x.status)
             order by (x.tingkat = 'kuat') desc, x.tgl) as daftar
    from (
      select k.id, d.nama as dnama, d.created_at as tgl, d.status,
             case when (k.kn <@ d.kn and d.kn <@ k.kn)
                    or (least(cardinality(k.kn), cardinality(d.kn)) >= 2
                        and length(k.kd) >= 4 and position(k.kd in d.ka) > 0)
                  then 'kuat' else 'mungkin' end as tingkat
      from k
      join d on d.y is not distinct from k.year and d.ks = k.ks and spmb_nama_mirip(k.kn, d.kn)
      where k.id = any(p_ids) and k.ks <> ''
    ) x
    group by x.id
  ),
  g(src, id) as (   -- kelompok tiap baris, termasuk yang tersambung berantai
    select x, x from unnest(p_ids) x
    union
    select g.src, e.ke from g join e on e.dari = g.id
  ),
  u as (   -- urutan input di dalam kelompok (1 = paling dulu)
    select g.src, g.id,
           row_number() over (partition by g.src order by t.created_at, t.id) as no,
           count(*) over (partition by g.src) as total
    from g join spmb_target t on t.id = g.id
  ),
  m as (
    select a.dari as id, jsonb_agg(jsonb_build_object(
             'id', b.id, 'nama', b.nama, 'sekolah', b.sekolah, 'desa', b.desa, 'dusun', b.dusun, 'rt', b.rt, 'rw', b.rw,
             'siswa_id', b.siswa_id, 'siswa_nama', b.siswa_nama, 'siswa_kelas', b.siswa_kelas,
             'created_at', b.created_at, 'input_ke', u.no)
             order by b.created_at, b.id) as mirip
    from e a
    join spmb_target b on b.id = a.ke
    join u on u.src = a.dari and u.id = a.ke
    where a.dari = any(p_ids)
    group by a.dari
  )
  select coalesce(jsonb_agg(to_jsonb(t) || jsonb_build_object(
           'mirip', coalesce(m.mirip, '[]'::jsonb), 'input_ke', u.no, 'input_total', u.total,
           'sudah_daftar', coalesce(sd.daftar, '[]'::jsonb))
           order by t.created_at desc), '[]'::jsonb)
  from spmb_target t
  join u on u.src = t.id and u.id = t.id
  left join m on m.id = t.id
  left join sd on sd.id = t.id
  where t.id = any(p_ids);
$$;
revoke all on function public.spmb_target_plus(uuid[]) from public, anon, authenticated;

-- ---------- 4. Fungsi lama, sekarang menyertakan "mirip" ----------
create or replace function public.spmb_target_add(
  p_pass text, p_siswa_id text, p_siswa_nama text, p_siswa_kelas text, p_row jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare r spmb_target; y text; n int;
begin
  perform spmb_require_siswa_id(p_pass, p_siswa_id);
  if coalesce(trim(p_siswa_id),'') = '' or coalesce(trim(p_siswa_nama),'') = '' then
    raise exception 'Identitas siswa tidak valid';
  end if;
  if p_row is null or jsonb_typeof(p_row) <> 'object' then raise exception 'Data tidak valid'; end if;
  if coalesce(trim(p_row->>'nama'),'') = '' then raise exception 'Nama target wajib diisi'; end if;
  if coalesce(trim(p_row->>'sekolah'),'') = '' then raise exception 'Sekolah wajib diisi'; end if;

  select count(*) into n from spmb_target where siswa_id = p_siswa_id;
  if n >= 300 then raise exception 'Batas jumlah target per siswa tercapai'; end if;

  select year::text into y from spmb_settings where id = 1;
  insert into spmb_target(year, siswa_id, siswa_nama, siswa_kelas, nama, sekolah, desa, dusun, rt, rw, kecamatan)
  values (y, p_siswa_id, left(trim(p_siswa_nama),150), left(trim(coalesce(p_siswa_kelas,'')),50),
          left(trim(p_row->>'nama'),150), left(trim(p_row->>'sekolah'),200),
          left(trim(coalesce(p_row->>'desa','')),100), left(trim(coalesce(p_row->>'dusun','')),100), left(trim(coalesce(p_row->>'rt','')),10),
          left(trim(coalesce(p_row->>'rw','')),10), left(trim(coalesce(p_row->>'kecamatan','')),100))
  returning * into r;
  return spmb_target_plus(array[r.id]) -> 0;
end $$;

create or replace function public.spmb_target_my(p_pass text, p_siswa_id text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require_siswa_id(p_pass, p_siswa_id);
  return spmb_target_plus(array(select id from spmb_target where siswa_id = p_siswa_id));
end $$;

create or replace function public.spmb_target_wali(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
declare c jsonb;
begin
  c := coalesce(spmb_sso_claims(p_pass, 'guru'), spmb_sso_claims(p_pass, 'wali'));
  if c is null then
    perform pg_sleep(0.5);
    raise exception 'Tidak berwenang (tiket tidak valid)' using errcode = '42501';
  end if;
  return spmb_target_plus(array(
    select t.id from spmb_target t
    where lower(trim(coalesce(t.siswa_kelas, ''))) in (
      select lower(trim(x)) from jsonb_array_elements_text(coalesce(c->'kl', '[]'::jsonb)) x)));
end $$;

create or replace function public.spmb_target_all(p_pass text)
returns jsonb
language plpgsql security definer
set search_path = public, extensions
as $$
begin
  perform spmb_require('panitia', p_pass);
  return spmb_target_plus(array(select id from spmb_target));
end $$;

notify pgrst, 'reload schema';
