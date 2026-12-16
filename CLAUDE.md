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
- `lib/state/audio_export.dart`: format ekspor, perkiraan ukuran, dan konversi, trim, info, peaks lewat `Isolate.run`.
- `native/src/high_pass.cpp`: High-Pass Butterworth orde 4 (dua biquad) dengan cutoff yang di-smooth.
- `native/src/noise_suppressor.cpp`: RNNoise (FetchContent, target `revoice_rnnoise`) di 48 kHz, frame 480 sampel, resampler internal untuk 44.1 kHz, kompensasi latensi 959 sampel untuk jalur dry.
- `native/src/resampler.cpp`: resampler streaming windowed-sinc (Kaiser, 64 tap) untuk NS dan transkrip.
- `native/src/audio_sinks.cpp`: antarmuka `AudioSink` untuk rekam dan ekspor ke WAV, FLAC, dan Ogg Opus.
- `native/src/ogg_opus_decoder.cpp`: decoder kustom miniaudio untuk Ogg Opus (pemutar, info, peaks, trim, transkrip file).
- `native/src/transcriber.cpp`: worker transkrip. Audio mono dari thread writer masuk ring 30 detik tanpa blokir, di-resample ke 16 kHz, lalu disegmentasi oleh Silero VAD (jendela 512 sampel, ambang 0,5/0,35): ujaran berakhir setelah hening 500 ms (900 ms untuk ujaran pendek), maksimal 10 detik (langsung) atau 25 detik (file) dengan potongan di probabilitas terendah. Tanpa VAD dipakai potongan berbasis energi. Chunk dinormalisasi ke puncak 0,7, prompt berisi kalimat jangkar bahasa plus teks berkepercayaan tinggi sebelumnya, dan segmen difilter (`transcript_filter`, kepercayaan < 0,4, pengulangan).
- `native/src/whisper_recognizer.cpp`: implementasi `SpeechRecognizer` dan `VoiceDetector` (Silero VAD) di atas whisper.cpp (FetchContent `REVOICE_WHISPER_TAG`), pemuatan model lewat path UTF-8, cek CPU (AVX2 di x86-64). Mode langsung: greedy, `audio_ctx` adaptif, fallback suhu 0,4. Mode file: beam search 5.
- `native/tests/test_transcriber.cpp`: test pemotongan chunk, segmentasi VAD, filter halusinasi, dan siklus sesi dengan recognizer palsu.
- `native/src/transcript_filter.cpp`: pembersih teks transkrip (pengulangan frasa, huruf non-Latin, halusinasi umum, baris kredit subtitle) dan prompt jangkar per bahasa.
- `native/cmake/embed_binary.cmake`: mengubah model Silero VAD (`for-tests-silero-v6.2.0-ggml.bin` dari whisper.cpp, MIT) menjadi array C++ yang ditanam ke `audio_engine` (`REVOICE_HAVE_VAD_MODEL`).
- `native/src/equalizer.cpp`: EQ parametrik 5 band (biquad RBJ: low shelf, tiga peak, high shelf), target di-smooth per sub-blok 32 sampel selama 20 ms, `BypassFader` untuk ON/OFF.
- `native/src/monitor_buffer.cpp`: ring SPSC 500 ms dari callback capture ke callback playback monitor, priming 20 ms, trim bila melebihi 60 ms, ramp volume 10 ms, dan pengaman feedback (puncak >= 0,89 selama 400 ms mematikan monitor).
- `android/app/src/main/kotlin/com/montsyy/revoice/AudioRouting.kt`: daftar input (`AudioManager.getDevices`), deteksi headphone, rute Bluetooth SCO/LE (`setCommunicationDevice` di API 31+, `startBluetoothSco` sebelumnya), dan callback perubahan perangkat.
- `lib/ui/input_monitor_card.dart`, `lib/ui/equalizer_editor.dart`: kartu pilih input dan monitoring headphone, editor EQ dengan kurva respons.
- `native/third_party/rnnoise_compat/os_support.h`: header kompatibilitas agar RNNoise terbangun di ARM.
- `lib/state/transcript.dart`: model transkrip, SRT/teks, dan sidecar `<audio>.transcript.json`.
- `lib/state/transcription_controller.dart`, `transcription_settings.dart`, `model_downloader.dart`: unduh model Whisper (file `.part`, cek magic ggml), muat model, sesi langsung dan file, simpan sidecar.
- `lib/ui/transcript_ui.dart`, `lib/ui/trim_editor_page.dart`: kartu transkrip langsung, halaman transkrip (salin, ekspor .txt/.srt), editor pangkas.

### Urutan Signal Chain
`Mic Input -> [ON/OFF] High-Pass -> [ON/OFF] Gain -> [ON/OFF] Noise Suppression -> [ON/OFF] Noise Gate -> [ON/OFF] Equalizer -> [ON/OFF] Compressor -> File Writer (WAV/FLAC/Opus) & Real-time Visualizer & [ON/OFF] Monitor Headphone`

Thread writer juga mengirim downmix mono ke `Transcriber` (non-blocking) bila transkrip langsung aktif dan model siap.

| Efek | Parameter | Rentang | Default |
|---|---|---|---|
| High-Pass | Cutoff | 40..250 Hz | 100 Hz (OFF) |
| Gain | Gain | -20 dB s/d +24 dB | 0 dB (ON) |
| Noise Suppression | Kekuatan | 0..100% | 100% (OFF) |
| Noise Gate | Threshold / Attack / Hold / Release | -80..0 dB / 1..100 ms / 10..500 ms / 10..1000 ms | -50 dB / 5 / 80 / 150 ms (OFF) |
| Equalizer | Band 0 low shelf / 1..3 peak / 4 high shelf: Frekuensi, Gain, Q | 30..500, 60..1000, 200..5000, 1000..12000, 2000..18000 Hz / -15..+15 dB / Q 0.3..2 (shelf), 0.3..8 (peak) | 100, 250, 1000, 3500, 8000 Hz / 0 dB / 0.71 (shelf), 1.0 (peak) (OFF) |
| Compressor | Threshold / Ratio / Attack / Release / Makeup | -60..0 dB / 1:1..20:1 / 1..100 ms / 10..1000 ms / 0..+24 dB | -18 dB / 3:1 / 10 / 120 ms / 0 dB (OFF) |

Tabel parameter tunggal ada di `native/src/dsp_chain.cpp` (`makeParamSpecs`) dan dicerminkan oleh `EngineParam` di `lib/ffi/audio_bindings.dart`. Test `test/native_engine_test.dart` memastikan keduanya identik; ubah keduanya bersamaan.

## 2. Standar Kode DSP Real-Time

Aturan untuk semua kode yang berjalan di audio callback (`onData` di `audio_engine.cpp`, `DspChain::process`, dan callback playback):
- **Tanpa alokasi memori.** Semua buffer (`process_buffer`, ring buffer, `writer_chunk`) dialokasikan saat `rv_engine_start` / `rv_engine_start_recording`, bukan di callback.
- **Tanpa lock, tanpa I/O, tanpa syscall blocking.** Tidak ada `std::mutex`, `printf`, `fopen`, `new`, `std::vector::push_back`, atau logging di callback.
- **Komunikasi antar-thread hanya lewat atomic dan SPSC ring buffer.**
  - UI ke audio: `ParameterBank` (`std::atomic<float>`, memory order relaxed), di-clamp dan divalidasi di sisi penulis.
  - Audio ke disk: `record_ring` (4 detik), dikuras thread writer setiap 5 ms; frame yang tidak muat dihitung di `dropped_frames`, tidak pernah memblokir.
  - Disk ke transkrip: thread writer mendorong mono ke ring `Transcriber` dengan `push` non-blocking; audio yang tidak muat dihitung di `dropped_ms`. Inferensi whisper berjalan di thread worker sendiri, tidak pernah di callback.
  - Audio ke UI: meter dipublikasikan lewat atomic, waveform lewat `waveform_ring` (100 titik per detik).
  - Capture ke monitor: `MonitorBuffer` (ring SPSC 500 ms) diisi callback capture setelah chain, dikuras callback playback monitor (device miniaudio terpisah, perangkat output default, f32). Callback playback tidak boleh mengalokasikan atau mengunci; underrun diisi nol lalu priming ulang. Monitor hanya dibuat ulang saat capture berhenti (`prepare` di `startCapture`), sedangkan ON/OFF memakai `resetConsumer` dan flag atomic. Status feedback hanya direset lewat OFF lalu ON dari UI.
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
- RNNoise (tarball rilis v0.2 dengan SHA256) dan whisper.cpp (git, `REVOICE_WHISPER_TAG`, default `v1.9.6`) juga diambil lewat FetchContent; override offline lewat `FETCHCONTENT_SOURCE_DIR_RNNOISE` dan `FETCHCONTENT_SOURCE_DIR_WHISPER`. Transkrip dapat dimatikan dengan `-DREVOICE_ENABLE_TRANSCRIPTION=OFF` (ABI tetap ada dan mengembalikan `RV_ERROR_UNSUPPORTED`).
- whisper/ggml dibangun statis tanpa OpenMP dan `GGML_NATIVE=OFF`. Di x86-64 desktop varian AVX2/FMA/F16C diaktifkan dan dijaga cek CPU saat runtime; di Android memakai baseline ABI.
- `flutter test` menjalankan transkrip FFI dengan model uji bila `REVOICE_WHISPER_TEST_MODEL` menunjuk `build/native/_deps/whisper-src/models/for-tests-ggml-tiny.bin`.
- libogg, libopus, dan libFLAC juga diambil lewat FetchContent (`REVOICE_OGG_TAG`, `REVOICE_OPUS_TAG`, `REVOICE_FLAC_TAG`) dan dibangun statis dengan `EXCLUDE_FROM_ALL`; override offline lewat `FETCHCONTENT_SOURCE_DIR_OGG`, `_OPUS`, `_FLAC`.
- Di Android, perekaman di latar belakang bergantung pada FlutterEngine yang di-cache (`RevoiceHost`): jangan hentikan `RecordingService` dari `onDestroy` Activity atau `onTaskRemoved`. Dart menangguhkan input mic setelah stop bila aplikasi tidak di latar depan.
