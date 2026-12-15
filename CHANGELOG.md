# Changelog

Semua perubahan penting pada Revoice dicatat di sini. Format mengikuti [Keep a Changelog](https://keepachangelog.com/id-ID/1.1.0/) dan penomoran versi mengikuti [Semantic Versioning](https://semver.org/lang/id/).

## [0.2.0] - 2026-12-15

### Ditambahkan
- Pilihan format rekaman di Pengaturan: WAV 16-bit, 24-bit, atau 32-bit float.
- Ekspor dan bagikan dalam format WAV 16/24-bit/float, FLAC, atau Opus (64 sampai 192 kbps) dengan perkiraan ukuran file. Konversi dilakukan engine native (libFLAC, libopus, libogg) di isolate terpisah.
- Android: tombol Jeda/Lanjut dan Stop di notifikasi rekaman, beserta durasi berjalan.
- Android: widget layar utama untuk mulai, jeda, dan hentikan rekaman.
- Android: permintaan izin notifikasi (Android 13+).

### Diperbaiki
- Android: rekaman tidak lagi menjadi hening ketika aplikasi ditutup dengan tombol Kembali atau di-swipe dari daftar Terbaru. Flutter engine kini di-cache, foreground service tidak dihentikan saat Activity ditutup, dan partial wake lock dipegang selama merekam.
- Android: `startForeground` dengan tipe mikrofon hanya dipanggil di Android 11+, sesuai ketersediaan konstanta API.

### Teknis
- C ABI naik ke versi 2 dengan fungsi `rv_export_audio`.

## [0.1.0] - 2026-12-15

Rilis pertama.

### Ditambahkan
- Perekam suara untuk Android, Linux, dan Windows: Record, Pause/Resume, Stop dengan penghitung durasi.
- Output WAV 16-bit PCM (dither TPDF), 44.1 kHz atau 48 kHz, mono atau stereo, disimpan lokal.
- Signal chain real-time `Gain -> Noise Gate -> Compressor`, masing-masing dengan switch ON/OFF tanpa klik (crossfade 10 ms).
  - Gain -20..+24 dB.
  - Noise Gate dengan Threshold, Attack, Hold, Release, dan indikator status.
  - Compressor dengan Threshold, Ratio, Attack, Release, Makeup, dan meter Gain Reduction.
- Preset efek: Netral, Vokal / Podcast, Ruang Bising, Musik Akustik.
- VU/Peak meter dBFS dengan indikator clip dan waveform langsung.
- Daftar rekaman dengan putar, cari posisi, ganti nama, hapus, bagikan (Android, Windows), dan ekspor (desktop).
- Pemilihan perangkat input, permintaan izin mikrofon otomatis, dan foreground service mikrofon di Android.
- Logo dan ikon aplikasi untuk semua platform, serta dialog Tentang.
