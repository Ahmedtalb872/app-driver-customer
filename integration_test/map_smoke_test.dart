// Runs on a real iOS simulator (see .github/workflows/run-customer-ios-simulator.yml).
// Puts the home screen's map widget on screen and keeps it there for 20 seconds,
// which is exactly where a TestFlight build closed right after the logo when
// the Google Maps key was missing. EXPECT_GOOGLE says which engine the build
// should pick: true when the key was built in, false when it was left out
// (then the app must fall back to flutter_map instead of crashing).
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gmaps;
import 'package:integration_test/integration_test.dart';

import 'package:alhudhud/core/widgets/real_map_widget.dart';

const _expectGoogle = bool.fromEnvironment('EXPECT_GOOGLE', defaultValue: true);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('home map shows without closing the app', (tester) async {
    await dotenv.load(fileName: 'app.env');

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: RealMapWidget(showControls: false, tintColorHex: '#00A651'),
          ),
        ),
      ),
    );

    // Give the native map view 20 seconds to be created and draw; a crash here
    // ends the test process and fails the step.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(find.byType(RealMapWidget), findsOneWidget);
    if (_expectGoogle) {
      expect(find.byType(gmaps.GoogleMap), findsOneWidget);
    } else {
      expect(find.byType(gmaps.GoogleMap), findsNothing);
      expect(find.byType(FlutterMap), findsOneWidget);
    }
  });
}
