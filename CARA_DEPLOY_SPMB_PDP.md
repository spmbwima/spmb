# SPMB di PDP (Siswa & Wali Kelas otomatis, Panitia & Admin manual)

Menu **SPMB** muncul di PDP untuk Admin, Guru, Kepala Sekolah, Staf, dan Siswa (Pengawas tidak).
Saat diklik muncul pilihan masuk:

| Pilihan | Cara masuk | Siapa |
|---|---|---|
| Siswa | **Otomatis** (akun siswa PDP). Akun non-siswa dibuka ke login Portal Siswa SPMB (manual) | semua |
| Wali Kelas | **Otomatis** | hanya guru yang punya penugasan wali kelas di tahun ajaran aktif |
| Panitia | **Manual** (kata sandi panitia SPMB), tab baru | semua |
| Admin | **Manual** (kata sandi admin SPMB), tab baru | semua |

## Urutan deploy (aman: lakukan berurutan)

### A. Project Supabase SPMB
1. SQL Editor → jalankan **`setup_sso_pdp.sql`** (prasyarat: `setup_auth.sql`, `setup_keamanan.sql`, `setup_portal_siswa.sql` sudah pernah dijalankan).
2. Edge Functions → buat function **`login-sso-pdp`**, tempel isi `supabase/functions/login-sso-pdp/index.ts`.
   - **Matikan "Verify JWT"** (atau deploy dengan `--no-verify-jwt`).
   - Secrets `RAPOR_URL` dan `RAPOR_SERVICE_KEY` sama dengan yang dipakai `sync-rapor` (kalau sudah ada, tidak perlu diisi lagi).
3. Upload `index.html` SPMB yang baru.

### B. Project Supabase PDP
4. SQL Editor → jalankan **`migrasi_spmb_akses.sql`** (supaya developer bisa mengunci/menyembunyikan SPMB).

### C. Hosting PDP
5. Buka **`spmb-launcher.js`**, sesuaikan `window.SPMB_URL` dengan alamat SPMB di hosting (dengan `/` di akhir). Nilai awal: `https://smkwima.github.io/spmb/`.
6. Upload semua berkas PDP yang berubah (lihat daftar di bawah).

## Berkas yang berubah / baru
**SPMB:** `index.html` (diubah), `setup_sso_pdp.sql` (baru), `supabase/functions/login-sso-pdp/index.ts` (baru).
**PDP:** `spmb-launcher.js` (baru), `migrasi_spmb_akses.sql` (baru), `portal.html`, `app-switcher.js`, `kepsek-nav.js`, `bottomnav.js`, `akses-guard.js`, `siswa.html`, `developer.html`, `sw.js`, `desktop/scripts/prepare.js`, dan nomor versi skrip di berkas `.html` lain.

## Cara kerja singkat
- PDP membawa token sesinya ke SPMB lewat bagian `#` pada URL (tidak dikirim ke server hosting, langsung dihapus dari alamat).
- SPMB menukarnya lewat Edge Function ke **tiket bertanda tangan** (berlaku 8 jam). Fungsi database memeriksa tanda tangan itu; siswa hanya bisa membaca/menambah/menghapus target **miliknya sendiri**.
- Tampilan SPMB terkunci ke satu portal (siswa atau wali kelas) dan ada tombol **Kembali ke PDP**.

## Portal Wali Kelas (baru, hanya baca)
Menampilkan target yang diinput siswa di kelas yang diampu: ringkasan (jumlah siswa, sudah/belum mengisi, total target), pencarian, filter "hanya yang belum mengisi", dan unduh Excel.
Daftar siswa kelas diambil dari tab **Data Guru/Siswa** SPMB — jalankan **Sinkron dari Rapor** supaya daftar "belum mengisi" lengkap.

## Catatan
- Link lama `?portal=siswa` (nama + kata sandi siswa bersama) tetap berfungsi.
- Pengawas: menu SPMB tidak ada, dan pemilih ditolak bila dibuka paksa.
