import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

/// Covers the desktop finalize path:
///  - Config.tempFilePath actually moves staging off the system temp dir
///  - a completing download renames onto the destination and leaves nothing
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory sandbox;
  late Directory staging;
  late Directory dest;
  late HttpServer server;
  late List<int> payload;
  late String url;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('moonfin_probe');
    staging = Directory('${sandbox.path}/.incoming')..createSync();
    dest = Directory('${sandbox.path}/Downloads')..createSync();

    payload = List<int>.generate(5 * 1024 * 1024, (i) => i % 256);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'http://${server.address.address}:${server.port}/movie.bin';
    server.listen((req) async {
      req.response.headers.contentType = ContentType.binary;
      req.response.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    sandbox.deleteSync(recursive: true);
    await FileDownloader().configure(
      desktopConfig: (Config.tempFilePath, Config.never),
    );
  });

  testWidgets('stages in the configured dir and renames onto destination', (
    _,
  ) async {
    final systemTemp = await getTemporaryDirectory();
    final before = systemTemp
        .listSync()
        .where((e) => e.path.contains('com.bbflight'))
        .length;

    await FileDownloader().configure(
      desktopConfig: (Config.tempFilePath, staging.path),
    );

    final task = DownloadTask(
      url: url,
      filename: 'movie.bin',
      baseDirectory: BaseDirectory.root,
      directory: dest.path.substring(1),
      updates: Updates.statusAndProgress,
    );

    var sawStagingFile = false;
    var stagedName = '';
    var running = true;
    unawaited(() async {
      while (running) {
        final entries = staging.listSync();
        if (entries.isNotEmpty) {
          sawStagingFile = true;
          stagedName = entries.first.path.split('/').last;
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }());

    final result = await FileDownloader().download(task);
    running = false;

    expect(result.status, TaskStatus.complete, reason: '${result.exception}');

    final finalFile = File('${dest.path}/movie.bin');
    expect(finalFile.existsSync(), isTrue);
    expect(finalFile.lengthSync(), payload.length);
    expect(finalFile.readAsBytesSync(), equals(payload));

    expect(
      sawStagingFile,
      isTrue,
      reason: 'configured staging dir was never used',
    );
    expect(
      stagedName.startsWith('com.bbflight.background_downloader'),
      isTrue,
      reason: 'unexpected staged file name: $stagedName',
    );
    expect(
      staging.listSync(),
      isEmpty,
      reason: 'temp file left behind after a completing rename',
    );

    final after = systemTemp
        .listSync()
        .where((e) => e.path.contains('com.bbflight'))
        .length;
    expect(after, before, reason: 'system temp dir was used for staging');
  });

  testWidgets('falls back to copy when staging is on another volume', (
    _,
  ) async {
    // /dev/shm is a separate mount from /tmp, so renameSync raises EXDEV and
    // the copy fallback has to carry the download.
    final shm = Directory('/dev/shm');
    if (!shm.existsSync()) {
      markTestSkipped('no /dev/shm to cross volumes with');
      return;
    }
    final crossStaging = Directory(
      '/dev/shm/moonfin_probe_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync();
    addTearDown(() => crossStaging.deleteSync(recursive: true));

    await FileDownloader().configure(
      desktopConfig: (Config.tempFilePath, crossStaging.path),
    );

    final task = DownloadTask(
      url: url,
      filename: 'crossvolume.bin',
      baseDirectory: BaseDirectory.root,
      directory: dest.path.substring(1),
      updates: Updates.statusAndProgress,
    );

    final result = await FileDownloader().download(task);
    expect(result.status, TaskStatus.complete, reason: '${result.exception}');

    final finalFile = File('${dest.path}/crossvolume.bin');
    expect(finalFile.existsSync(), isTrue);
    expect(finalFile.lengthSync(), payload.length);
    expect(finalFile.readAsBytesSync(), equals(payload));
    expect(
      crossStaging.listSync(),
      isEmpty,
      reason: 'copy fallback left its temp file behind',
    );
  });
}
