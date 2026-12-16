import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

class DownloadCancelled implements Exception {
  const DownloadCancelled();

  @override
  String toString() => 'Unduhan dibatalkan.';
}

class DownloadException implements Exception {
  const DownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class DownloadToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    for (final listener in List.of(_listeners)) {
      listener();
    }
  }

  void onCancel(void Function() listener) => _listeners.add(listener);
}

typedef DownloadProgress = void Function(int received, int? total);

abstract interface class ModelDownloader {
  Future<void> download(Uri uri, File target, {required DownloadToken token, DownloadProgress? onProgress});
}

const List<int> kGgmlMagic = [0x6c, 0x6d, 0x67, 0x67];

Future<bool> looksLikeGgmlModel(File file) async {
  RandomAccessFile? handle;
  try {
    handle = await file.open();
    if (await handle.length() < 1024 * 1024) {
      return false;
    }
    final head = await handle.read(4);
    if (head.length != 4) {
      return false;
    }
    for (var i = 0; i < 4; i++) {
      if (head[i] != kGgmlMagic[i]) {
        return false;
      }
    }
    return true;
  } on FileSystemException {
    return false;
  } finally {
    await handle?.close();
  }
}

class HttpModelDownloader implements ModelDownloader {
  HttpModelDownloader({HttpClient Function()? clientFactory}) : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;

  @override
  Future<void> download(Uri uri, File target, {required DownloadToken token, DownloadProgress? onProgress}) async {
    final client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 20)
      ..userAgent = 'Revoice';
    token.onCancel(() => client.close(force: true));
    final part = File('${target.path}.part');
    IOSink? sink;
    try {
      await target.parent.create(recursive: true);
      final request = await client.getUrl(uri);
      request.followRedirects = true;
      request.maxRedirects = 8;
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw DownloadException('Server membalas ${response.statusCode}.');
      }
      final total = response.contentLength > 0 ? response.contentLength : null;
      sink = part.openWrite();
      var received = 0;
      var lastReport = 0;
      await for (final chunk in response.timeout(const Duration(seconds: 30))) {
        if (token.isCancelled) {
          throw const DownloadCancelled();
        }
        sink.add(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
        received += chunk.length;
        if (received - lastReport >= 256 * 1024 || received == total) {
          lastReport = received;
          onProgress?.call(received, total);
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (token.isCancelled) {
        throw const DownloadCancelled();
      }
      if (total != null && received != total) {
        throw const DownloadException('Unduhan terputus sebelum selesai.');
      }
      onProgress?.call(received, total);
      if (await target.exists()) {
        await target.delete();
      }
      await part.rename(target.path);
    } on DownloadCancelled {
      rethrow;
    } on DownloadException {
      rethrow;
    } on TimeoutException {
      throw const DownloadException('Koneksi terlalu lambat atau terputus.');
    } on Object catch (error) {
      if (token.isCancelled) {
        throw const DownloadCancelled();
      }
      if (error is SocketException || error is HttpException || error is HandshakeException) {
        throw const DownloadException('Tidak dapat terhubung ke server model. Periksa koneksi internet.');
      }
      throw DownloadException('Unduhan gagal: $error');
    } finally {
      await sink?.close();
      client.close(force: true);
      await deleteQuietly(part);
    }
  }
}

Future<void> deleteQuietly(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
    }
  } on FileSystemException {
    return;
  }
}
