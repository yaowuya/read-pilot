// Run with `flutter test --no-pub --reporter expanded tool/reader_paging_benchmark.dart`.
// Add --dart-define=APP_FONT=true to include the bundled Noto Sans SC font.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/ui/reader/reader_paginator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'measure reader pagination with one long or many short paragraphs',
    () async {
      const appFont = bool.fromEnvironment('APP_FONT');
      const family = appFont ? 'NotoSansSC' : null;
      if (appFont) {
        final font = FontLoader(family!)
          ..addFont(
            File(
              'assets/fonts/NotoSansSC.ttf',
            ).readAsBytes().then((b) => ByteData.sublistView(b)),
          );
        await font.load();
      }
      final short = '清晨山路雨初歇，松间溪水缓缓流。' * 4;
      for (final round in [0, 1, 2]) {
        for (final count in round == 0 ? [8] : [128, 256]) {
          for (final giant in [true, false]) {
            final paragraphs = giant
                ? [short * count]
                : List.filled(count, short);
            var shaped = 0;
            var calls = 0;
            final watch = Stopwatch()..start();
            final layout = ReaderPageLayout(
              ReaderPaginator.paginateSteps(
                title: '试读章节',
                paragraphs: paragraphs,
                maxWidth: 360,
                maxHeight: 640,
                bodyStyle: const TextStyle(
                  fontFamily: family,
                  fontSize: 20,
                  height: 1.7,
                ),
                titleStyle: const TextStyle(
                  fontFamily: family,
                  fontSize: 24,
                  height: 1.4,
                ),
                firstPageChromeHeight: 32,
                onLayout: (length) {
                  shaped += length;
                  calls++;
                },
              ).whereType<ReaderPage>(),
            );
            watch.stop();
            expect(
              layout.pages.expand((p) => p.fragments).map((f) => f.text).join(),
              short * count,
            );
            expect(layout.pages.every((p) => p.usedHeight <= 640.01), isTrue);
            if (round == 0) continue; // Warm-up not included.
            // ignore: avoid_print
            print(
              'bench r=$round shape=${giant ? "giant" : "short"} units=${short.length * count} pages=${layout.pages.length} calls=$calls shaped=$shaped us=${watch.elapsedMicroseconds}',
            );
          }
        }
      }
    },
  );
}
