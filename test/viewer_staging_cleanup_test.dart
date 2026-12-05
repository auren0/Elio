import 'dart:io';

import 'package:elio/core/usb/viewer_staging_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'removes only old marked viewer stages with expected contents',
    () async {
      final root = await Directory.systemTemp.createTemp('elio_cleanup_test_');
      try {
        Future<Directory> stage(String name) =>
            Directory('${root.path}/$name').create();
        final stale = await stage('viewer_STALE');
        final owner = await markViewerStage(stale);
        await owner.close();
        final marker = File('${stale.path}/.elio-owner');
        await marker.setLastModified(
          DateTime.now().subtract(const Duration(days: 2)),
        );
        await File('${stale.path}/media.mp4').writeAsString('partial');
        final recent = await stage('viewer_RECENT');
        final recentLock = await markViewerStage(recent);
        await recentLock.close();
        final foreign = await stage('viewer_FOREIGN');
        await File('${foreign.path}/personal.jpg').writeAsString('keep');
        final extra = await stage('viewer_EXTRA');
        final extraLock = await markViewerStage(extra);
        await extraLock.close();
        await File('${extra.path}/.elio-owner')
            .setLastModified(DateTime.now().subtract(const Duration(days: 2)));
        await File('${extra.path}/personal.jpg').writeAsString('keep');
        final active = await stage('viewer_ACTIVE');
        final activeLock = await markViewerStage(active);
        await File('${active.path}/.elio-owner')
            .setLastModified(DateTime.now().subtract(const Duration(days: 2)));

        await cleanupStaleViewerStages(root);

        expect(await stale.exists(), isFalse);
        expect(await recent.exists(), isTrue);
        expect(
          await File('${foreign.path}/personal.jpg').readAsString(),
          'keep',
        );
        expect(await File('${extra.path}/personal.jpg').readAsString(), 'keep');
        expect(await active.exists(), isTrue);
        await activeLock.close();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );
}
