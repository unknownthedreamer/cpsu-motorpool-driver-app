import 'dart:convert';

import 'package:cpsumotorpooldriverapp/services/api_config.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cpsumotorpooldriverapp/pages/dashboard.dart';

void main() {
  testWidgets('dashboard shows trip buttons without the active trips tile', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: DriverDashboard()));

    expect(find.text('Create Trip Ticket'), findsNothing);
    expect(find.text('My Trips'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Scheduled Trips'), findsOneWidget);
    expect(find.text('Active Trips'), findsNothing);
  });
  testWidgets(
    'future approved card disables start and refreshes after the server starts it',
    (tester) async {
      final scope = ApiConfig.storageNamespace;
      FlutterSecureStorage.setMockInitialValues({
        '$scope:auth_token': 'dashboard fixture',
        '$scope:email': 'driver@example.test',
        '$scope:role': 'driver',
      });
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(440, 1100);
      addTearDown(tester.view.reset);
      final row = <String, dynamic>{
        'id': 4,
        'origin': 'San Carlos',
        'destination': 'Calatrava',
        'status': 'approved',
        'effective_status': 'scheduled',
        'scheduled_departure': DateTime.now()
            .toUtc()
            .add(const Duration(days: 2))
            .toIso8601String(),
        'movements': [
          {'movement_no': 1, 'status': 'scheduled'},
        ],
      };
      final client = MockClient((request) async {
        if (request.url.path.endsWith('my-trips')) {
          return http.Response(jsonEncode([row]), 200);
        }
        if (request.url.path.endsWith('notifications')) {
          return http.Response('[]', 200);
        }
        return http.Response('{}', 404);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: DriverDashboard()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('SCHEDULED'), findsOneWidget);
        expect(find.text('APPROVED'), findsOneWidget);
        expect(find.text('IN PROGRESS'), findsNothing);
        final start = find.widgetWithText(ElevatedButton, 'Start Trip');
        expect(tester.widget<ElevatedButton>(start).onPressed, isNull);
        row['status'] = 'active';
        row['effective_status'] = 'active';
        row['movements'] = [
          {'movement_no': 1, 'status': 'active'},
        ];
        await tester.pump(const Duration(seconds: 15));
        await tester.pump();
        expect(find.text('IN PROGRESS'), findsWidgets);
        expect(find.text('SCHEDULED'), findsNothing);
        expect(find.widgetWithText(ElevatedButton, 'End Trip'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      }, () => client);
    },
  );
}
