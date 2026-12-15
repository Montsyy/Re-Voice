<p align="center"><img src="assets/branding/revoice_logo.png" width="128" alt="Logo Revoice"></p>

# Revoice

Versi terbaru: **0.2.0** (lihat [CHANGELOG.md](CHANGELOG.md)).

Perekam suara lintas platform (Windows, Linux, Android) dengan pemrosesan audio real-time. UI dibangun dengan Flutter, sedangkan engine audio dan DSP ditulis dalam C++17 di atas [miniaudio](https://miniaud.io) dan dipanggil lewat `dart:ffi`.

## Fitur

- **Signal chain:** `Mic -> [ON/OFF] Gain -> [ON/OFF] Noise Gate -> [ON/OFF] Compressor -> WAV + visualizer`.
  - **Gain (Pre-Amp):** -20 dB sampai +24 dB, default 0 dB.
  - **Noise Gate:** Threshold -80..0 dB, Attack 1..100 ms, Hold 10..500 ms, Release 10..1000 ms, indikator Terbuka/Tertutup.
  - **Compressor:** Threshold -60..0 dB, Ratio 1:1..20:1, Attack 1..100 ms, Release 10..1000 ms, Makeup 0..+24 dB, meter Gain Reduction.
  - Setiap efek punya switch ON/OFF independen dengan crossfade 10 ms sehingga tidak ada pop/klik saat diubah di tengah rekaman. Saat OFF, sinyal lewat tanpa perubahan (bit-exact).
- **Perekaman:** Record, Pause/Resume, Stop dengan penghitung durasi real-time. Output WAV 16-bit PCM (dengan dither TPDF), 24-bit PCM, atau 32-bit float (dipilih di Pengaturan), 44.1 kHz atau 48 kHz, mono atau stereo.
- **Visualisasi:** meter Peak/RMS dalam dBFS untuk input dan output, peak hold, indikator klipping merah (ketuk untuk reset), dan waveform live.
- **Panel efek:** kartu terpisah per efek, slider otomatis redup dan nonaktif saat switch OFF, preset (Netral, Vokal/Podcast, Ruang Bising, Musik Akustik).
- **Manajemen rekaman:** daftar rekaman dengan pemutar (seek), ganti nama, hapus, bagikan (Android, Windows), dan ekspor lewat dialog simpan (Windows, Linux).
- **Format ekspor dan bagikan:** WAV 16-bit, WAV 24-bit, WAV 32-bit float, FLAC (lossless, 16 atau 24-bit mengikuti sumber), atau Opus dalam kontainer Ogg (64/96/128/192 kbps) untuk file jauh lebih kecil. Dialog menampilkan perkiraan ukuran; konversi berjalan di isolate terpisah di engine native (libFLAC, libopus, libogg).
- **Izin mikrofon:** diminta otomatis di Android (`RECORD_AUDIO`), dengan arahan ke Pengaturan bila ditolak permanen. Izin notifikasi (Android 13+) diminta sekali agar notifikasi rekaman terlihat.
- **Rekam di latar belakang (Android):** selama merekam, foreground service bertipe mikrofon dan partial wake lock menjaga rekaman tetap berjalan saat layar mati, aplikasi ditutup dengan tombol Kembali, atau di-swipe dari daftar Terbaru. Flutter engine di-cache sehingga engine audio tidak ikut dihancurkan bersama Activity.
- **Notifikasi dan widget (Android):** notifikasi rekaman menampilkan durasi berjalan serta tombol Jeda/Lanjut dan Stop. Widget layar utama "Perekam Revoice" menyediakan tombol Rekam, lalu Jeda/Lanjut dan Stop selama merekam.
- **Ketahanan:** header WAV diperbarui tiap sekitar 1 detik, perangkat input yang terputus atau disk penuh akan menghentikan rekaman dan menyimpan file secara otomatis, rekaman kosong dibuang.

## Struktur Proyek

```text
native/                    Engine C++ (miniaudio, DSP, WAV writer, player) + unit test
  include/audio_engine.h   C ABI untuk dart:ffi
  src/                     audio_engine, dsp_chain, gain, noise_gate, compressor, wav_writer, audio_player
  tests/                   test_dsp.cpp (sinyal sintetis), test_engine.cpp (C ABI, backend null)
lib/
  ffi/audio_bindings.dart  Binding dart:ffi
  state/                   Controller perekam/pemutar, pengaturan, repositori rekaman
  ui/                      Halaman, waveform, VU meter, kartu efek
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

Versi aplikasi diatur di `pubspec.yaml` (`version: 0.2.0+2`, angka setelah `+` adalah versionCode Android) dan dicerminkan oleh `kAppVersion` di `lib/app_info.dart`; test `test/app_info_test.dart` memastikan keduanya sama.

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

Variabel lingkungan `REVOICE_RECORDINGS_DIR` dapat menimpa folder ini (berguna untuk pengujian di desktop). Nama file default: `Rekaman_YYYY-MM-DD_HH-MM-SS.wav`.

## Pengujian

Engine native (tanpa mikrofon fisik, memakai sinyal sintetis dan backend null miniaudio):
```bash
cmake -S native -B build/native -G Ninja -DCMAKE_BUILD_TYPE=Release
cmake --build build/native -j
ctest --test-dir build/native --output-on-failure
```
`test_dsp` memverifikasi akurasi Gain (-20..+24 dB), pemotongan noise oleh Noise Gate beserta attack/hold/release, rasio dan soft knee Compressor, makeup, serta bypass bit-exact dan transisi ON/OFF tanpa klik. `test_engine` menguji C ABI: siklus rekam/jeda/stop di 44.1 dan 48 kHz, isi header WAV, pemutar, pemrosesan offline, serta ekspor FLAC (diverifikasi lossless dengan decoder libFLAC), Opus (header Ogg, granule, dan level sinyal), dan WAV 24-bit/float.

Sisi Flutter:
```bash
flutter analyze
flutter test
```
Test Dart mencakup pengaturan efek, repositori rekaman (parsing WAV, rename, hapus), controller perekam (izin, perangkat terputus, disk penuh, siklus hidup aplikasi, aksi notifikasi dan widget Android), ekspor (pemilihan format, bitrate, salin tanpa konversi), widget (slider nonaktif saat OFF, alur rekam, daftar rekaman), dan integrasi FFI ke `build/native/libaudio_engine.so` (otomatis di-skip bila library belum dibangun; path lain dapat diberikan lewat `REVOICE_ENGINE_LIB`).

## Catatan dan Batasan

- Rekaman selalu disimpan sebagai WAV; FLAC dan Opus hanya tersedia saat ekspor atau bagikan. MP3 dan AAC tidak disertakan karena Opus memberi kualitas lebih baik pada bitrate yang sama tanpa masalah lisensi encoder.
- Beberapa ROM Android (mis. dengan penghemat baterai agresif) tetap dapat menghentikan aplikasi di latar belakang; kecualikan Revoice dari optimasi baterai bila rekaman panjang terputus.
- Batas ukuran file WAV adalah 4 GB (sekitar 6,2 jam stereo 48 kHz 16-bit); rekaman dihentikan dan disimpan otomatis saat batas tercapai.
- Di Android 13+, notifikasi foreground service hanya terlihat di laci notifikasi bila izin notifikasi diberikan; perekaman tetap berjalan tanpa izin tersebut.
- Di Linux, fitur Bagikan tidak tersedia (keterbatasan `share_plus`); gunakan Ekspor atau Buka folder.
