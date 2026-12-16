<p align="center"><img src="assets/branding/revoice_logo.png" width="128" alt="Logo Revoice"></p>

# Revoice

Versi terbaru: **0.4.0** (lihat [CHANGELOG.md](CHANGELOG.md)).

Perekam suara lintas platform (Windows, Linux, Android) dengan pemrosesan audio real-time. UI dibangun dengan Flutter, sedangkan engine audio dan DSP ditulis dalam C++17 di atas [miniaudio](https://miniaud.io) dan dipanggil lewat `dart:ffi`.

## Fitur

- **Signal chain:** `Mic -> [ON/OFF] High-Pass -> [ON/OFF] Gain -> [ON/OFF] Noise Suppression -> [ON/OFF] Noise Gate -> [ON/OFF] Equalizer -> [ON/OFF] Compressor -> File + visualizer (+ monitor headphone)`.
  - **High-Pass Filter:** Butterworth orde 4, cutoff 40..250 Hz (default 100 Hz) untuk membuang dengung, rumble, dan suara angin.
  - **Gain (Pre-Amp):** -20 dB sampai +24 dB, default 0 dB.
  - **Noise Suppression:** peredam bising berbasis RNNoise (jaringan saraf) di 48 kHz dengan kekuatan 0..100%, efektif untuk bising konstan seperti kipas, AC, dan dengung. Latensi sekitar 20 ms dikompensasi sehingga dry/wet tetap sejajar.
  - **Noise Gate:** Threshold -80..0 dB, Attack 1..100 ms, Hold 10..500 ms, Release 10..1000 ms, indikator Terbuka/Tertutup.
  - **Equalizer:** parametrik 5 band (low shelf 30..500 Hz, tiga peak 60 Hz..12 kHz, high shelf 2..18 kHz), gain -15..+15 dB, Q 0.3..8 (shelf 0.3..2), dengan kurva respons langsung.
  - **Compressor:** Threshold -60..0 dB, Ratio 1:1..20:1, Attack 1..100 ms, Release 10..1000 ms, Makeup 0..+24 dB, meter Gain Reduction.
  - Setiap efek punya switch ON/OFF independen dengan crossfade 10 ms sehingga tidak ada pop/klik saat diubah di tengah rekaman. Saat OFF, sinyal lewat tanpa perubahan (bit-exact).
- **Input & monitoring:** pilih mikrofon (di Android: internal, headset kabel, USB, Bluetooth; di desktop: semua perangkat input sistem) dan dengar langsung hasil efek lewat headphone dengan tombol ON/OFF, volume, dan perkiraan latensi. Ada peringatan bila output adalah speaker; monitor mati otomatis saat feedback terdeteksi atau headphone dicabut.
- **Perekaman:** Record, Pause/Resume, Stop dengan penghitung durasi real-time, 44.1 kHz atau 48 kHz, mono atau stereo.
- **Format hemat ruang:** rekam langsung ke Opus (16 sampai 96 kbps, default 32 kbps sekitar 240 KB per menit) atau FLAC lossless (sekitar setengah WAV), selain WAV 16-bit (dither TPDF), 24-bit, dan 32-bit float. Pengaturan menampilkan perkiraan ukuran per menit untuk setiap format. Sebagai perbandingan, WAV 16-bit 48 kHz stereo memakan sekitar 11 MB per menit.
- **Transkrip langsung:** ucapan diubah menjadi teks saat merekam memakai [whisper.cpp](https://github.com/ggml-org/whisper.cpp), sepenuhnya di perangkat. Model (Tiny ±31 MB, Base ±57 MB, Small ±181 MB, Large v3 Turbo ±547 MB) diunduh sekali dari Hugging Face. Silero VAD tertanam di engine untuk memotong per kalimat dan membuang hening, ditambah filter halusinasi agar tidak muncul teks berulang atau bahasa lain. Bahasa bisa dipilih (Indonesia, Inggris, deteksi otomatis, dan lainnya). Transkrip tersimpan sebagai `<rekaman>.transcript.json`, bisa disalin (teks biasa atau dengan waktu) dan diekspor ke `.txt` atau subtitle `.srt`. Rekaman lama dapat ditranskrip dari menu rekaman.
- **Pemangkasan (trim):** editor sederhana dengan waveform, dua pegangan seleksi, putar seleksi, lalu simpan sebagai file baru atau timpa asli. Format asli dipertahankan, fade 3 ms di tiap ujung mencegah klik, dan transkrip ikut dipangkas.
- **Visualisasi:** meter Peak/RMS dalam dBFS untuk input dan output, peak hold, indikator klipping merah (ketuk untuk reset), dan waveform live.
- **Panel efek:** kartu terpisah per efek, slider otomatis redup dan nonaktif saat switch OFF, preset (Netral, Podcast, Vokal / Nyanyi, Wawancara, Suara Hangat, Jernih / Presentasi, Rapat / Kelas, Ruang Bising, Musik Akustik, Telepon / Radio Lama).
- **Manajemen rekaman:** daftar rekaman WAV, FLAC, dan Opus dengan pemutar (seek), ganti nama, pangkas, transkrip, hapus, bagikan (Android, Windows), dan ekspor lewat dialog simpan (Windows, Linux).
- **Format ekspor dan bagikan:** WAV 16-bit, WAV 24-bit, WAV 32-bit float, FLAC (lossless, 16 atau 24-bit mengikuti sumber), atau Opus dalam kontainer Ogg (32/64/96/128/192 kbps) untuk file jauh lebih kecil. Dialog menampilkan perkiraan ukuran; konversi berjalan di isolate terpisah di engine native (libFLAC, libopus, libogg).
- **Izin mikrofon:** diminta otomatis di Android (`RECORD_AUDIO`), dengan arahan ke Pengaturan bila ditolak permanen. Izin notifikasi (Android 13+) diminta sekali agar notifikasi rekaman terlihat.
- **Rekam di latar belakang (Android):** selama merekam, foreground service bertipe mikrofon dan partial wake lock menjaga rekaman tetap berjalan saat layar mati, aplikasi ditutup dengan tombol Kembali, atau di-swipe dari daftar Terbaru. Flutter engine di-cache sehingga engine audio tidak ikut dihancurkan bersama Activity.
- **Notifikasi dan widget (Android):** notifikasi rekaman menampilkan durasi berjalan serta tombol Jeda/Lanjut dan Stop. Widget layar utama "Perekam Revoice" menyediakan tombol Rekam, lalu Jeda/Lanjut dan Stop selama merekam.
- **Ketahanan:** header WAV diperbarui tiap sekitar 1 detik, perangkat input yang terputus atau disk penuh akan menghentikan rekaman dan menyimpan file secara otomatis, rekaman kosong dibuang.

## Struktur Proyek

```text
native/                    Engine C++ (miniaudio, DSP, penulis WAV/FLAC/Opus, player, transkrip) + unit test
  include/audio_engine.h   C ABI untuk dart:ffi
  src/                     audio_engine, dsp_chain, high_pass, gain, noise_suppressor, noise_gate, equalizer,
                           compressor, monitor_buffer, resampler, audio_sinks, wav_writer, ogg_opus_decoder,
                           audio_player, audio_export, transcriber, transcript_filter, whisper_recognizer
  cmake/                   embed_binary.cmake (menanam model Silero VAD ke library)
  third_party/             header kompatibilitas RNNoise untuk build ARM
  tests/                   test_dsp.cpp (sinyal sintetis), test_engine.cpp (C ABI, backend null),
                           test_transcriber.cpp (pemotongan chunk transkrip dengan recognizer palsu)
lib/
  ffi/audio_bindings.dart  Binding dart:ffi
  state/                   Controller perekam/pemutar/transkrip, pengaturan, repositori rekaman, unduhan model
  ui/                      Halaman, waveform, VU meter, kartu efek, transkrip, editor pangkas
test/                      Test Dart (unit, widget, integrasi FFI)
android/ linux/ windows/   Runner platform yang ikut membangun native/
```

Detail arsitektur dan standar kode real-time ada di [CLAUDE.md](CLAUDE.md).

## Dependensi Sistem

Semua platform:
- Flutter SDK stable 3.50 atau lebih baru (Dart 3.14+), lihat `flutter doctor`.
- CMake 3.18+ dan Git. miniaudio, libogg, libopus, dan libFLAC diunduh otomatis lewat CMake FetchContent pada build pertama (perlu akses ke github.com) lalu dibangun statis ke dalam library engine. Untuk build offline, arahkan `-DFETCHCONTENT_SOURCE_DIR_MINIAUDIO=`, `-DFETCHCONTENT_SOURCE_DIR_OGG=`, `-DFETCHCONTENT_SOURCE_DIR_OPUS=`, dan `-DFETCHCONTENT_SOURCE_DIR_FLAC=` ke salinan lokal.

### Linux
- Compiler C/C++17 (GCC 9+ atau Clang 10+), Ninja, pkg-config.
- GTK 3 untuk runner Flutter, header ALSA tidak diperlukan (miniaudio memuat ALSA/PulseAudio/PipeWire secara dinamis saat runtime).

Debian/Ubuntu:
```bash
sudo apt-get install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev git
```
Fedora:
```bash
sudo dnf install clang cmake ninja-build gtk3-devel git
```
Runtime: PulseAudio, PipeWire (dengan pipewire-pulse) atau ALSA.

### Windows
- Windows 10/11 64-bit.
- Visual Studio 2022 dengan workload **Desktop development with C++** (MSVC, Windows SDK, CMake).
- Akses mikrofon untuk aplikasi desktop harus diizinkan di **Settings > Privacy & security > Microphone**.

### Android
- Android Studio atau Android SDK command-line tools, dengan:
  - Android SDK Platform 36, Build-Tools 36.
  - NDK 28.2.13676358 (sesuai `flutter.ndkVersion`).
  - CMake 3.22.1 (dari SDK Manager).
- JDK 21 (lint AGP 9 gagal pada JDK 17).
- Perangkat atau emulator Android 7.0 (API 24) ke atas. Di emulator, aktifkan input mikrofon host (Extended controls > Microphone).

Contoh instalasi paket SDK lewat command line:
```bash
sdkmanager "platform-tools" "platforms;android-36" "build-tools;36.0.0" "ndk;28.2.13676358" "cmake;3.22.1"
flutter config --android-sdk <path-android-sdk>
```

## Build dan Run

Siapkan dependensi Dart sekali:
```bash
flutter pub get
```

### Linux
```bash
flutter run -d linux
flutter build linux --release
./build/linux/x64/release/bundle/revoice
```
Bundle berisi `lib/libaudio_engine.so` di samping `libapp.so`; salin seluruh folder `bundle/` bila mendistribusikan.

### Windows
Jalankan dari "Developer PowerShell for VS 2022" atau terminal biasa setelah Visual Studio terpasang:
```powershell
flutter run -d windows
flutter build windows --release
.\build\windows\x64\runner\Release\revoice.exe
```
`audio_engine.dll` disalin otomatis ke folder yang sama dengan `revoice.exe`.

### Android
```bash
flutter devices
flutter run -d <id-perangkat>
flutter build apk --release
flutter build appbundle --release
```
Library `libaudio_engine.so` dibangun oleh Gradle melalui `externalNativeBuild` untuk semua ABI (arm64-v8a, armeabi-v7a, x86_64) dan dikemas ke dalam APK.

APK release ditandatangani dengan debug key bawaan Android SDK, sehingga dapat langsung dipasang (sideload) tetapi tidak ditujukan untuk Play Store.

## Rilis

Versi aplikasi diatur di `pubspec.yaml` (`version: 0.4.0+4`, angka setelah `+` adalah versionCode Android) dan dicerminkan oleh `kAppVersion` di `lib/app_info.dart`; test `test/app_info_test.dart` memastikan keduanya sama.

Membuat rilis:
1. Naikkan versi di `pubspec.yaml` dan `lib/app_info.dart`, lalu tambahkan bagian `## [x.y.z]` di `CHANGELOG.md`.
2. Merge ke `main`.
3. Workflow `.github/workflows/release.yml` membaca versi dari `pubspec.yaml`. Bila tag `vx.y.z` belum ada, workflow membuat tag tersebut, membangun APK, bundle Linux (`.tar.gz`), dan Windows (`.zip`), lalu menerbitkan GitHub Release dengan catatan dari `CHANGELOG.md`. Push ke `main` tanpa kenaikan versi tidak menghasilkan rilis.

Workflow juga berjalan bila tag `v*` di-push manual (tag harus sama dengan versi di `pubspec.yaml`), dan dapat dijalankan ulang lewat "Run workflow" (workflow_dispatch) untuk membangun ulang rilis versi saat ini.

Logo dan semua ikon platform (launcher Android termasuk adaptive dan themed icon, ikon jendela Linux, `app_icon.ico` Windows) dihasilkan dari satu sumber:
```bash
pip install cairosvg pillow
python3 tool/generate_icons.py
```
File `linux/revoice.desktop` disertakan di bundle Linux untuk integrasi menu desktop.

## Lokasi Rekaman

| Platform | Folder |
|---|---|
| Linux | `~/Documents/Revoice` (direktori XDG Documents) |
| Windows | `%USERPROFILE%\Documents\Revoice` |
| Android | `Android/data/com.montsyy.revoice/files/Recordings` (penyimpanan khusus aplikasi, gunakan menu Bagikan untuk mengirim file) |

Variabel lingkungan `REVOICE_RECORDINGS_DIR` dapat menimpa folder ini (berguna untuk pengujian di desktop). Nama file default: `Rekaman_YYYY-MM-DD_HH-MM-SS.<wav|flac|opus>`. Model transkrip disimpan di folder data aplikasi (`models/`).

## Pengujian

Engine native (tanpa mikrofon fisik, memakai sinyal sintetis dan backend null miniaudio):
```bash
cmake -S native -B build/native -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build/native -j
ctest --test-dir build/native --output-on-failure
```
`test_dsp` memverifikasi respons Equalizer (gain di frekuensi tengah, shelf, bypass bit-exact, sweep tanpa NaN), buffer monitoring (priming, trim latensi, underrun, ramp volume, pengaman feedback), respons High-Pass (-3 dB di cutoff, redaman rumble), reduksi noise RNNoise pada sinyal bising sintetis, akurasi Gain (-20..+24 dB), pemotongan noise oleh Noise Gate beserta attack/hold/release, rasio dan soft knee Compressor, makeup, serta bypass bit-exact dan transisi ON/OFF tanpa klik. `test_engine` menguji C ABI: siklus rekam/jeda/stop di 44.1 dan 48 kHz, isi header WAV, pemutar, pemrosesan offline, serta ekspor FLAC (diverifikasi lossless dengan decoder libFLAC), Opus (header Ogg, granule, dan level sinyal), dan WAV 24-bit/float, rekam langsung ke FLAC dan Opus, info/peaks/trim, serta API transkrip (termasuk transkrip end-to-end dengan model uji whisper). `test_transcriber` memastikan audio dipotong per kalimat oleh VAD (atau di jeda hening tanpa VAD), chunk panjang dibatasi, halusinasi dan baris kredit dibuang, hening dilewati, antrean penuh tidak pernah memblokir thread perekam, dan sesi dapat dibatalkan.

Sisi Flutter:
```bash
flutter analyze
flutter test
```
Test Dart mencakup pengaturan efek, repositori rekaman (parsing WAV, FLAC STREAMINFO, durasi Ogg Opus, rename, hapus beserta transkrip), transkrip (SRT, teks berwaktu, unduh model, sesi langsung dan file, pembatalan), pemangkasan (timpa asli, kegagalan aman), controller perekam (izin, perangkat terputus, disk penuh, siklus hidup aplikasi, aksi notifikasi dan widget Android), ekspor (pemilihan format, bitrate, salin tanpa konversi), widget (slider nonaktif saat OFF, alur rekam, daftar rekaman), dan integrasi FFI ke `build/native/libaudio_engine.so` (otomatis di-skip bila library belum dibangun; path lain dapat diberikan lewat `REVOICE_ENGINE_LIB`). Set `REVOICE_WHISPER_TEST_MODEL=build/native/_deps/whisper-src/models/for-tests-ggml-tiny.bin` untuk ikut menjalankan transkrip FFI dengan model uji.

## Catatan dan Batasan

- MP3 dan AAC tidak disertakan karena Opus memberi kualitas lebih baik pada bitrate yang sama tanpa masalah lisensi encoder.
- Transkrip membutuhkan internet hanya untuk mengunduh model sekali. Di PC x86-64, transkrip membutuhkan CPU dengan AVX2 (hampir semua CPU sejak 2013); di CPU lama fitur ini dinonaktifkan. Di ponsel kelas bawah, model Tiny atau transkrip setelah rekaman lebih disarankan; bila perangkat tertinggal, teks muncul dengan jeda dan sebagian audio bisa terlewat (ditandai di kartu transkrip).
- Akurasi transkrip bergantung pada model: Base cukup untuk bahasa Indonesia yang jelas dan tenang, Small jauh lebih akurat, dan Large v3 Turbo paling akurat (disarankan di PC). Model Tiny tidak disarankan untuk bahasa Indonesia.
- Monitoring memakai perangkat output default sistem. Latensi total bergantung pada perangkat; headphone Bluetooth menambah sekitar 150 sampai 300 ms sehingga headphone kabel atau USB lebih nyaman untuk monitoring.
- Mikrofon Bluetooth di Android memakai mode panggilan (SCO, 16 kHz) sehingga kualitasnya lebih rendah dari mikrofon internal atau USB.
- Beberapa ROM Android (mis. dengan penghemat baterai agresif) tetap dapat menghentikan aplikasi di latar belakang; kecualikan Revoice dari optimasi baterai bila rekaman panjang terputus.
- Batas ukuran file WAV adalah 4 GB (sekitar 6,2 jam stereo 48 kHz 16-bit); rekaman dihentikan dan disimpan otomatis saat batas tercapai.
- Di Android 13+, notifikasi foreground service hanya terlihat di laci notifikasi bila izin notifikasi diberikan; perekaman tetap berjalan tanpa izin tersebut.
- Di Linux, fitur Bagikan tidak tersedia (keterbatasan `share_plus`); gunakan Ekspor atau Buka folder.
