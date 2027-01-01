import 'package:flutter_test/flutter_test.dart';
import 'package:lw_file_system/lw_file_system.dart';

void main() {
  final time = DateTime.utc(2025);
  final later = time.add(const Duration(minutes: 5));
  SyncFile file(String path, {bool upload = false, bool download = false}) =>
      SyncFile(
        location: AssetLocation(path: path),
        isDirectory: false,
        localLastModified: upload ? later : time,
        remoteLastModified: download ? later : time,
        syncedLastModified: time,
      );
  SyncFileSummary folder(
    List<SyncFile> files, [
    List<SyncOperation> ops = const [],
  ]) => SyncFile.aggregateStatus(files, ops, path: '/A/B/', isDirectory: true);

  test('a folder needs evidence and ignores siblings with a common prefix', () {
    expect(folder([]).status, isNull);
    expect(folder([file('/A/BC/note', upload: true)]).status, isNull);
    expect(folder([file('/A/B/note')]).status, FileSyncStatus.synced);
  });

  test('folder summaries are independent of order and include descendants', () {
    final clean = file('/A/B/one');
    final upload = file('/A/B/sub/two', upload: true);
    final download = file('/A/B/three', download: true);
    expect(folder([clean, upload]).status, FileSyncStatus.localLatest);
    expect(folder([upload, clean]), folder([clean, upload]));
    expect(folder([clean, download]).status, FileSyncStatus.remoteLatest);
    expect(folder([download, upload]), (
      status: null,
      pending: 2,
      failed: false,
    ));
  });

  test('a queued move affects both ends and descendants, once per target', () {
    final move = SyncOperation(
      SyncOperationType.move,
      '/C',
      destination: '/A/B',
    );
    final update = SyncOperation(
      SyncOperationType.update,
      '/A/B/note',
      status: SyncOperationStatus.failed,
    );
    final result = folder([file('/A/B/note', upload: true)], [move, update]);
    expect(result.pending, 2);
    expect(result.failed, isTrue);
    for (final path in ['/C', '/C/note', '/A/B/note']) {
      expect(SyncFile.aggregateStatus([], [move], path: path).pending, 1);
    }
    expect(
      folder([], [
        SyncOperation(
          SyncOperationType.delete,
          '/A/B/x',
          status: SyncOperationStatus.completed,
        ),
      ]).pending,
      0,
    );
  });
}
