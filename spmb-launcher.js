/* spmb-launcher.js
 * -----------------------------------------------------------------
 * Pintu masuk SPMB dari PDP (konsep sama seperti Asesmen).
 * Tautan SPMB (atribut data-sso="spmb") dicegat:
 *
 *   Akun siswa          -> LANGSUNG masuk Portal Siswa SPMB, tanpa kotak pilihan.
 *   Guru, Kepala Sekolah, Staf, Admin -> muncul pilihan masuk sebagai:
 *     Guru / Kepala Sekolah -> OTOMATIS.
 *        Guru : lihat pendaftar, input calon siswa, edit/hapus data miliknya sendiri;
 *               bila wali kelas (tahun ajaran aktif) ada tab "Target Siswa Kelas".
 *        KS   : hanya lihat data calon siswa yang sudah terinput.
 *        (Staf/Admin: pilihan otomatis "Wali Kelas" bila punya penugasan wali kelas.)
 *     Panitia  -> login MANUAL (kata sandi panitia) di tab baru. (guru bisa ditugaskan sebagai panitia)
 *     Admin    -> login MANUAL (kata sandi admin) di tab baru.
 *
 * Masuk otomatis: token sesi PDP dibawa lewat bagian # pada URL (tidak ikut dikirim ke
 * server hosting dan langsung dihapus dari alamat oleh SPMB), lalu SPMB menukarnya ke
 * tiket lewat Edge Function login-sso-pdp.
 *
 * Pengawas Sekolah tidak mendapat akses SPMB.
 * Harus dimuat SETELAH supabase-client.js.
 * -----------------------------------------------------------------
 */
(function () {
  'use strict';
  if (window.SpmbLauncher) return;

  // Alamat aplikasi SPMB di hosting, dengan garis miring di akhir. SESUAIKAN.
  window.SPMB_URL = window.SPMB_URL || 'https://spmbwima.github.io/spmb/';

  var sedangBuka = false;

  function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }

  function pasangGaya() {
    if (document.getElementById('spmbPickStyle')) return;
    var st = document.createElement('style');
    st.id = 'spmbPickStyle';
    st.textContent =
      '.spmbp-bg{position:fixed;inset:0;background:rgba(15,23,42,.55);z-index:99990;display:flex;align-items:center;justify-content:center;padding:16px;}' +
      '.spmbp{background:#fff;color:#0f172a;border-radius:20px;width:min(440px,100%);max-height:calc(100vh - 32px);overflow:auto;box-shadow:0 24px 60px rgba(15,23,42,.35);padding:20px;font-family:inherit;}' +
      '.spmbp__h{display:flex;align-items:flex-start;justify-content:space-between;gap:12px;margin-bottom:4px;}' +
      '.spmbp__t{font-size:18px;font-weight:800;margin:0;}' +
      '.spmbp__s{font-size:12.5px;color:#64748b;margin:2px 0 14px;line-height:1.4;}' +
      '.spmbp__x{border:0;background:#f1f5f9;color:#475569;width:30px;height:30px;border-radius:999px;font-size:18px;line-height:1;cursor:pointer;flex-shrink:0;}' +
      '.spmbp__x:hover{background:#e2e8f0;}' +
      '.spmbp__list{display:grid;gap:10px;}' +
      '.spmbp__opt{display:flex;align-items:center;gap:12px;width:100%;text-align:left;border:1px solid #e2e8f0;background:#fff;color:inherit;border-radius:14px;padding:12px 14px;cursor:pointer;font-family:inherit;}' +
      '.spmbp__opt:hover{border-color:#5eead4;background:#f0fdfa;}' +
      '.spmbp__opt:disabled{opacity:.55;cursor:not-allowed;}' +
      '.spmbp__ic{width:38px;height:38px;border-radius:11px;display:flex;align-items:center;justify-content:center;flex-shrink:0;font-size:18px;}' +
      '.spmbp__ic--hijau{background:#dcfce7;color:#15803d;}.spmbp__ic--teal{background:#ccfbf1;color:#0f766e;}' +
      '.spmbp__ic--oranye{background:#ffedd5;color:#c2410c;}.spmbp__ic--ungu{background:#ede9fe;color:#6d28d9;}' +
      '.spmbp__n{font-size:14.5px;font-weight:800;display:flex;align-items:center;gap:8px;flex-wrap:wrap;}' +
      '.spmbp__d{font-size:12px;color:#64748b;margin-top:2px;line-height:1.35;}' +
      '.spmbp__tag{font-size:10px;font-weight:800;letter-spacing:.03em;text-transform:uppercase;padding:1px 7px;border-radius:999px;background:#ccfbf1;color:#0f766e;}' +
      '.spmbp__tag--man{background:#fef3c7;color:#92400e;}' +
      '.spmbp__err{margin-top:12px;font-size:12.5px;color:#b91c1c;background:#fee2e2;border-radius:10px;padding:8px 10px;display:none;}' +
      '@media (prefers-color-scheme:dark){.spmbp{background:#1e293b;color:#f1f5f9;}.spmbp__s,.spmbp__d{color:#94a3b8;}.spmbp__x{background:#334155;color:#cbd5e1;}' +
      '.spmbp__opt{background:#0f172a;border-color:#334155;}.spmbp__opt:hover{background:#134e4a;border-color:#2dd4bf;}}';
    document.head.appendChild(st);
  }

  // Siapa yang sedang masuk PDP? -> { peran, wali: [nama kelas] }
  async function kenaliPengguna() {
    var ses = await supabaseClient.auth.getSession();
    var user = ses && ses.data && ses.data.session && ses.data.session.user;
    if (!user) throw new Error('no session');
    var peran = null;
    var pr = await supabaseClient.from('profiles').select('role').eq('id', user.id).maybeSingle();
    if (pr && pr.data && pr.data.role) peran = String(pr.data.role);
    if (!peran) {
      var sw = await supabaseClient.from('siswa').select('id').eq('auth_user_id', user.id).maybeSingle();
      if (sw && sw.data) peran = 'siswa';
    }
    var wali = [];
    if (peran && peran !== 'siswa' && peran !== 'pengawas') {
      try {
        var ta = await supabaseClient.from('tahun_ajaran').select('id').eq('is_aktif', true).maybeSingle();
        if (ta && ta.data) {
          var wk = await supabaseClient.from('wali_kelas').select('kelas(nama)').eq('guru_id', user.id).eq('tahun_ajaran_id', ta.data.id);
          if (wk && !wk.error && wk.data) {
            wk.data.forEach(function (w) { if (w.kelas && w.kelas.nama && wali.indexOf(w.kelas.nama) < 0) wali.push(w.kelas.nama); });
          }
        }
      } catch (e) { /* tanpa penugasan wali kelas */ }
    }
    return { peran: peran, wali: wali };
  }

  function bukaManual(portal) {
    // login manual: halaman login portal itu saja, di tab baru
    var a = document.createElement('a');
    a.href = window.SPMB_URL + '?portal=' + portal;
    a.target = '_blank'; a.rel = 'noopener';
    document.body.appendChild(a); a.click(); a.remove();
  }

  async function masukOtomatis(sebagai) {
    var ses = await supabaseClient.auth.getSession();   // token otomatis diperbarui bila hampir habis
    var tk = ses && ses.data && ses.data.session && ses.data.session.access_token;
    if (!tk) throw new Error('no session');
    var dari = location.origin + location.pathname.replace(/[^/]*$/, '') + 'portal.html';
    location.href = window.SPMB_URL + '#sso=' + encodeURIComponent(tk) + '&as=' + sebagai + '&from=' + encodeURIComponent(dari);
  }

  function tutup() {
    var bg = document.getElementById('spmbPick');
    if (bg) bg.remove();
    sedangBuka = false;
  }

  function tampilkanPilihan(info) {
    pasangGaya();
    var punyaWali = info.wali.length > 0;
    var pertama;
    if (info.peran === 'guru') {
      pertama = { k: 'guru', warna: 'teal', ikon: '🧑‍🏫', nama: 'Guru', tag: 'Otomatis', nonaktif: false,
        desc: 'Lihat pendaftar, input calon siswa, edit/hapus data sendiri.' + (punyaWali ? ' Plus pantau target siswa kelas ' + info.wali.join(', ') + '.' : '') };
    } else if (info.peran === 'kepsek') {
      pertama = { k: 'ks', warna: 'teal', ikon: '🏫', nama: 'Kepala Sekolah', tag: 'Otomatis', nonaktif: false,
        desc: 'Lihat data calon siswa yang sudah terinput (hanya lihat).' };
    } else {
      pertama = { k: 'wali', warna: 'teal', ikon: '🧑‍🏫', nama: 'Wali Kelas', tag: punyaWali ? 'Otomatis' : '', nonaktif: !punyaWali,
        desc: punyaWali ? 'Pantau target siswa kelas ' + info.wali.join(', ') + '. Masuk otomatis.' : 'Belum ada penugasan wali kelas di tahun ajaran aktif.' };
    }
    var opsi = [
      pertama,
      { k: 'panitia', warna: 'oranye', ikon: '✅', nama: 'Panitia', tag: 'Login manual', desc: 'Verifikasi pendaftar dan rekap. Login dengan kata sandi panitia.' },
      { k: 'admin', warna: 'ungu', ikon: '🔐', nama: 'Admin', tag: 'Login manual', desc: 'Pengaturan formulir, data master, dan kata sandi. Login dengan kata sandi admin.' }
    ];

    var bg = document.createElement('div');
    bg.className = 'spmbp-bg';
    bg.id = 'spmbPick';
    bg.innerHTML =
      '<div class="spmbp" role="dialog" aria-modal="true" aria-label="Masuk SPMB">' +
      '<div class="spmbp__h"><div><h3 class="spmbp__t">Masuk SPMB</h3>' +
      '<p class="spmbp__s">Pilih masuk sebagai apa. Guru / Kepala Sekolah masuk otomatis; Panitia dan Admin login manual.</p></div>' +
      '<button type="button" class="spmbp__x" aria-label="Tutup">×</button></div>' +
      '<div class="spmbp__list">' + opsi.map(function (o) {
        return '<button type="button" class="spmbp__opt" data-k="' + o.k + '"' + (o.nonaktif ? ' disabled' : '') + '>' +
          '<span class="spmbp__ic spmbp__ic--' + o.warna + '">' + o.ikon + '</span>' +
          '<span style="min-width:0;"><span class="spmbp__n">' + esc(o.nama) +
          (o.tag ? '<span class="spmbp__tag' + (o.tag === 'Otomatis' ? '' : ' spmbp__tag--man') + '">' + o.tag + '</span>' : '') + '</span>' +
          '<span class="spmbp__d" style="display:block;">' + esc(o.desc) + '</span></span></button>';
      }).join('') + '</div>' +
      '<div class="spmbp__err" id="spmbpErr"></div></div>';
    document.body.appendChild(bg);

    bg.addEventListener('click', function (e) { if (e.target === bg) tutup(); });
    bg.querySelector('.spmbp__x').addEventListener('click', tutup);
    document.addEventListener('keydown', function esc2(e) { if (e.key === 'Escape') { tutup(); document.removeEventListener('keydown', esc2); } });

    bg.querySelectorAll('.spmbp__opt').forEach(function (b) {
      b.addEventListener('click', async function () {
        var k = b.getAttribute('data-k');
        if (k === 'panitia' || k === 'admin') { bukaManual(k); tutup(); return; }
        // guru / kepala sekolah / wali kelas: masuk otomatis
        b.disabled = true;
        try { await masukOtomatis(k); }
        catch (err) {
          b.disabled = false;
          var e = document.getElementById('spmbpErr');
          e.style.display = 'block';
          e.textContent = 'Sesi PDP sudah berakhir. Silakan masuk lagi ke PDP, lalu buka SPMB.';
        }
      });
    });
  }

  async function buka() {
    if (sedangBuka) return;
    sedangBuka = true;
    try {
      // SPMB bisa dikunci/disembunyikan developer (tabel akses_aplikasi, kode 'spmb').
      var ak = window.AksesAplikasi ? await AksesAplikasi.muat() : null;
      if (ak && ak.peran === 'pengawas') { alert('SPMB tidak tersedia untuk Pengawas Sekolah.'); sedangBuka = false; return; }
      var kunci = ak && ak.kunci && ak.kunci.spmb;
      if (kunci && ak.peran !== 'developer') {
        alert('SPMB sedang dikunci.\n' + (kunci.keterangan || 'Hubungi admin atau developer.'));
        sedangBuka = false; return;
      }
      var info = await kenaliPengguna();
      if (info.peran === 'pengawas') { alert('SPMB tidak tersedia untuk Pengawas Sekolah.'); sedangBuka = false; return; }
      if (info.peran === 'siswa') { await masukOtomatis('siswa'); return; } // siswa: langsung masuk
      tampilkanPilihan(info);
    } catch (err) {
      sedangBuka = false;
      alert('Sesi PDP sudah berakhir. Silakan masuk lagi ke PDP, lalu buka SPMB.');
    }
  }

  window.SpmbLauncher = { buka: buka };

  // Kembali lewat tombol Back (halaman diambil dari cache browser): tautan SPMB bisa diklik lagi.
  window.addEventListener('pageshow', function (e) { if (e.persisted) tutup(); });

  document.addEventListener('click', function (e) {
    var a = e.target && e.target.closest ? e.target.closest('a[data-sso="spmb"]') : null;
    if (!a) return;
    e.preventDefault();
    buka();
  });
})();
