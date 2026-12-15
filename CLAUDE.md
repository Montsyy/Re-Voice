# CLAUDE.md

Panduan arsitektur, standar kode DSP real-time, dan perintah build untuk aplikasi perekam suara lintas platform (Windows, Linux, Android) yang dikembangkan di lingkungan cloud/CI.

Nama aplikasi: **Revoice**

## 1. Ringkasan Arsitektur
- **Frontend / UI:** Flutter (Dart) untuk Windows, Linux, dan Android.
- **Audio & DSP Engine:** C++17 menggunakan library single-header `miniaudio` untuk I/O audio lintas OS (WASAPI, ALSA/PulseAudio/PipeWire, AAudio/OpenSL ES).
- **Bridge:** `dart:ffi` memanggil fungsi C ABI (`extern "C"`) dari shared library (`libaudio_engine.so` / `audio_engine.dll`).

### Struktur Direktori Wajib
```text
├── native/
│   ├── CMakeLists.txt          # FetchContent miniaudio + build shared lib & unit test
│   ├── include/
│   │   └── audio_engine.h      # C ABI publik untuk dart:ffi (tipe C murni)
│   ├── src/
│   │   ├── audio_engine.cpp    # Manajemen device miniaudio & thread disk writer
│   │   ├── dsp_chain.cpp       # Orkestrasi urutan efek & metering
│   │   ├── gain.cpp            # Modul Pre-Amp Gain
│   │   ├── noise_gate.cpp      # Modul Noise Gate (Attack/Hold/Release)
│   │   └── compressor.cpp      # Modul Dynamic Range Compressor + Makeup Gain
│   └── tests/
│       └── test_dsp.cpp        # Unit test DSP mandiri (sinyal sintetis, tanpa mic fisik)
├── lib/
│   ├── ffi/
│   │   └── audio_bindings.dart # Wrapper dart:ffi & manajemen pointer native
│   ├── state/                  # State management parameter rekaman & efek
│   └── ui/                     # Komponen UI (Waveform, VU Meter, Card Efek)
└── android/app/build.gradle*   # Integrasi externalNativeBuild ke native/CMakeLists.txt
```

File pendukung tambahan:
- `native/src/dsp_common.h`: konversi dB, `LinearSmoother`, `BypassFader`, `ScopedNoDenormals`.
- `native/src/spsc_ring_buffer.h`: ring buffer lock-free single-producer single-consumer.
- `native/src/wav_writer.cpp`: penulis WAV (PCM 16-bit dengan dither TPDF, 24-bit, float 32-bit).
- `native/src/audio_player.cpp`: pemutar WAV dan FLAC untuk daftar rekaman.
- `native/src/audio_export.cpp`: konversi offline ke WAV 16/24/float, FLAC (libFLAC), dan Opus dalam Ogg (libopus, libogg) lewat `rv_export_audio`.
- `native/src/file_util.h`, `native/src/decoder_util.h`: buka file dan decoder miniaudio dengan path UTF-8 (wide path di Windows).
- `native/tests/test_engine.cpp`: test C ABI end-to-end memakai backend null miniaudio.
- `android/app/src/main/kotlin/com/montsyy/revoice/`: `RevoiceHost` (FlutterEngine yang di-cache dan MethodChannel `revoice/platform`), `MainActivity` (izin mikrofon dan notifikasi), `RecordingService` (foreground service mikrofon, wake lock, notifikasi dengan aksi), `RecordingActionReceiver` (aksi Jeda/Lanjut/Stop ke Dart), dan `RecorderWidget` (widget layar utama).
- `lib/state/audio_export.dart`: format ekspor, perkiraan ukuran, dan konversi lewat `Isolate.run`.

### Urutan Signal Chain
`Mic Input -> [ON/OFF] Gain -> [ON/OFF] Noise Gate -> [ON/OFF] Compressor -> WAV File Writer & Real-time Visualizer`

| Efek | Parameter | Rentang | Default |
|---|---|---|---|
| Gain | Gain | -20 dB s/d +24 dB | 0 dB (ON) |
| Noise Gate | Threshold / Attack / Hold / Release | -80..0 dB / 1..100 ms / 10..500 ms / 10..1000 ms | -50 dB / 5 / 80 / 150 ms (OFF) |
| Compressor | Threshold / Ratio / Attack / Release / Makeup | -60..0 dB / 1:1..20:1 / 1..100 ms / 10..1000 ms / 0..+24 dB | -18 dB / 3:1 / 10 / 120 ms / 0 dB (OFF) |

Tabel parameter tunggal ada di `native/src/dsp_chain.cpp` (`makeParamSpecs`) dan dicerminkan oleh `EngineParam` di `lib/ffi/audio_bindings.dart`. Test `test/native_engine_test.dart` memastikan keduanya identik; ubah keduanya bersamaan.

## 2. Standar Kode DSP Real-Time

Aturan untuk semua kode yang berjalan di audio callback (`onData` di `audio_engine.cpp`, `DspChain::process`, dan callback playback):
- **Tanpa alokasi memori.** Semua buffer (`process_buffer`, ring buffer, `writer_chunk`) dialokasikan saat `rv_engine_start` / `rv_engine_start_recording`, bukan di callback.
- **Tanpa lock, tanpa I/O, tanpa syscall blocking.** Tidak ada `std::mutex`, `printf`, `fopen`, `new`, `std::vector::push_back`, atau logging di callback.
- **Komunikasi antar-thread hanya lewat atomic dan SPSC ring buffer.**
  - UI ke audio: `ParameterBank` (`std::atomic<float>`, memory order relaxed), di-clamp dan divalidasi di sisi penulis.
  - Audio ke disk: `record_ring` (4 detik), dikuras thread writer setiap 5 ms; frame yang tidak muat dihitung di `dropped_frames`, tidak pernah memblokir.
  - Audio ke UI: meter dipublikasikan lewat atomic, waveform lewat `waveform_ring` (100 titik per detik).
- **Bypass tanpa klik.** Setiap ON/OFF efek memakai `BypassFader` (crossfade linear 10 ms); perubahan parameter gain dan makeup memakai `LinearSmoother` 20 ms. Saat bypass penuh, sinyal bit-exact passthrough.
- **Denormal.** `ScopedNoDenormals` mengaktifkan FTZ/DAZ (SSE, AArch64 FPCR, ARMv7 FPSCR) selama pemrosesan blok.
- **Keamanan numerik.** Nilai non-finite ditolak di `ParameterBank`; detektor dan envelope dijepit agar tidak menghasilkan NaN/Inf.
- **Henti rekaman yang aman.** `stopRecordingInternal` menonaktifkan flag rekam, menunggu satu batas callback (`callback_count`), lalu menghentikan dan join thread writer sebelum header WAV difinalisasi. Header diperbarui tiap sekitar 1 detik sehingga file tetap terbaca bila aplikasi crash.
- **C ABI.** Hanya tipe C murni di `audio_engine.h`; setiap fungsi ABI menangkap semua exception C++ dan mengembalikan kode `RV_ERROR_*`. Naikkan `RV_ABI_VERSION` (dan `kEngineAbiVersion` di Dart) bila struct atau signature berubah.
- **Sisi Dart.** Panggilan FFI cepat (`set_param`, `get_snapshot`, `read_waveform`) memakai `isLeaf: true`. Buffer snapshot/waveform dialokasikan sekali (`calloc`) dan dilepas di `dispose`, dengan `NativeFinalizer` sebagai jaring pengaman. UI melakukan polling per frame (Ticker), bukan callback dari thread audio.
- **Gaya kode.** C++17, warning level tinggi (`-Wall -Wextra -Wpedantic -Wshadow`, MSVC `/W4`), build bersih dengan `-DREVOICE_WARNINGS_AS_ERRORS=ON`. Tidak menambahkan komentar di dalam kode.

Setiap perubahan DSP wajib disertai test sintetis di `native/tests/test_dsp.cpp` (sinus, noise, burst) dan harus lolos juga di bawah ASan/UBSan dan TSan.

## 3. Perintah Build

```bash
cmake -S native -B build/native -G Ninja -DCMAKE_BUILD_TYPE=Release -DREVOICE_WARNINGS_AS_ERRORS=ON
cmake --build build/native -j
ctest --test-dir build/native --output-on-failure

cmake -S native -B build/native-asan -G Ninja -DCMAKE_BUILD_TYPE=Debug \
  -DCMAKE_CXX_FLAGS="-fsanitize=address,undefined -fno-omit-frame-pointer" \
  -DCMAKE_C_FLAGS="-fsanitize=address,undefined"
cmake --build build/native-asan -j && ctest --test-dir build/native-asan --output-on-failure

cmake -S native -B build/native-tsan -G Ninja -DCMAKE_BUILD_TYPE=Debug \
  -DCMAKE_CXX_FLAGS="-fsanitize=thread" -DCMAKE_C_FLAGS="-fsanitize=thread"
cmake --build build/native-tsan -j && ctest --test-dir build/native-tsan --output-on-failure

flutter pub get
flutter analyze
flutter test

flutter build linux --release
flutter build windows --release
flutter build apk --release
```

Catatan:
- `flutter test` menjalankan juga `test/native_engine_test.dart` bila `build/native/libaudio_engine.so` (atau variabel `REVOICE_ENGINE_LIB`) tersedia; jika tidak, test FFI di-skip.
- Build Linux dan Windows memanggil `add_subdirectory(../native)` dari `linux/CMakeLists.txt` dan `windows/CMakeLists.txt` lalu menyalin library engine ke bundle.
- Build Android memakai `externalNativeBuild` di `android/app/build.gradle.kts` (CMake 3.22.1, NDK sesuai `flutter.ndkVersion`, `ANDROID_STL=c++_static`).
- miniaudio diambil lewat FetchContent (git, tag `0.11.26`). Untuk build offline, arahkan `-DFETCHCONTENT_SOURCE_DIR_MINIAUDIO=<path>` ke salinan lokal.
- libogg, libopus, dan libFLAC juga diambil lewat FetchContent (`REVOICE_OGG_TAG`, `REVOICE_OPUS_TAG`, `REVOICE_FLAC_TAG`) dan dibangun statis dengan `EXCLUDE_FROM_ALL`; override offline lewat `FETCHCONTENT_SOURCE_DIR_OGG`, `_OPUS`, `_FLAC`.
- Di Android, perekaman di latar belakang bergantung pada FlutterEngine yang di-cache (`RevoiceHost`): jangan hentikan `RecordingService` dari `onDestroy` Activity atau `onTaskRemoved`. Dart menangguhkan input mic setelah stop bila aplikasi tidak di latar depan.
