import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:cpsumotorpooldriverapp/theme/app_theme.dart';
import 'package:cpsumotorpooldriverapp/pages/offline_trips_page.dart';
import 'package:cpsumotorpooldriverapp/services/offline_trips.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _OfflineFixture extends OfflineTrips {
  int writes = 0;

  @override
  Future<String> unlock(String passphrase) async => 'fixture@example.test';

  @override
  Future<OfflineRow?> synchronize({bool refresh = false}) async =>
      throw const OfflineTripException('Service unavailable', 503);

  @override
  Future<void> record(String email, int tripId, int sequence) async {
    expect(tripId, 4);
    expect(sequence, 2);
    writes++;
  }

  @override
  Future<OfflineRow> view(String account) async => {
    'trips': [
      {
        'id': 4,
        'status': 'active',
        'offline_grant': 'fixture',
        'destination': 'Calatrava',
        'vehicle': {'name': 'Campus Van'},
        'movements': [
          {'movement_no': 1, 'status': 'active'},
        ],
      },
    ],
    'queue': [
      if (writes > 0) {'trip_id': 4, 'sequence': 2, 'status': 'pending'},
    ],
    'confirmed_trips': [
      {
        'trip_id': 1,
        'destination': 'San Carlos',
        'occurred_at': '2026-12-04T01:00:00Z',
      },
    ],
  };
}

void main() {
  for (final (width, scale) in [(320, 1.5), (360, 1.0), (390, 1.0)]) {
    testWidgets(
      'offline controls remain usable at $width px and $scale text scale',
      (tester) async {
        tester.view.physicalSize = Size(width.toDouble(), 680);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final service = _OfflineFixture();
        const captureKey = ValueKey('offline-capture');
        final capturePath = Platform.environment['CPSU_OFFLINE_CAPTURE'];
        if (capturePath != null) {
          await tester.runAsync(() async {
            final bytes = await File('assets/fonts/fonts.ttf').readAsBytes();
            final loader = FontLoader('OfflineCapture')
              ..addFont(Future.value(ByteData.sublistView(bytes)));
            await loader.load();
            if (Platform.environment['CPSU_OFFLINE_ICON_FONT']
                case final String iconFont) {
              final icons = ByteData.sublistView(
                await File(iconFont).readAsBytes(),
              );
              await (FontLoader(
                'MaterialIcons',
              )..addFont(Future.value(icons))).load();
            }
          });
        }
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: AppColors.primary,
                primary: AppColors.primary,
                surface: AppColors.glassFill,
              ),
              fontFamily: capturePath == null ? null : 'OfflineCapture',
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: RepaintBoundary(
              key: captureKey,
              child: OfflineTripsPage(service: service, initiallyOffline: true),
            ),
          ),
        );
        await tester.enterText(find.byType(TextField), 'fixture passphrase');
        expect(
          tester.widget<TextField>(find.byType(TextField)).obscureText,
          isTrue,
        );
        await tester.tap(find.byTooltip('Show passphrase'));
        await tester.pump();
        expect(
          tester.widget<TextField>(find.byType(TextField)).obscureText,
          isFalse,
        );
        await tester.tap(find.byTooltip('Hide passphrase'));
        await tester.pump();
        expect(
          tester.widget<TextField>(find.byType(TextField)).obscureText,
          isTrue,
        );
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller?.text,
          'fixture passphrase',
        );
        await tester.tap(find.text('Unlock trips'));
        await tester.pumpAndSettle();
        expect(find.text('Calatrava'), findsOneWidget);
        if (Platform.environment['CPSU_OFFLINE_CAPTURE']
            case final String path) {
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(captureKey),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: 2);
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            try {
              await File(
                path.replaceFirst(RegExp(r'\.png$'), '-$width.png'),
              ).writeAsBytes(bytes!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        }
        expect(find.text('Connection unavailable'), findsOneWidget);
        expect(find.text('Tracker status unavailable'), findsNothing);
        expect(find.text('View trip details'), findsOneWidget);
        await tester.scrollUntilVisible(find.text('Mark as Arrived'), 100);
        await tester.tap(find.text('Mark as Arrived'));
        await tester.pumpAndSettle();
        expect(service.writes, 0);
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
        expect(service.writes, 1);
        await tester.scrollUntilVisible(find.text('Failed'), 100);
        expect(find.text('Failed'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Saved trip history').hitTestable(),
          120,
        );
        await tester.tap(find.text('Saved trip history'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.textContaining('San Carlos').hitTestable(),
          100,
        );
        expect(find.textContaining('San Carlos'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
