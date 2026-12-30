// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/main.dart';
import 'package:whoop_companion/ui/progress_ring.dart';

void main() {
  test('app entry point is constructible', () {
    expect(const WhoopCompanionApp(), isA<Widget>());
  });

  testWidgets('progress ring displays its score and context', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ProgressRing(
            label: 'Recovery',
            value: 72,
            detail: 'estimated / 100',
            color: Colors.green,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Recovery'), findsOneWidget);
    expect(find.text('72'), findsOneWidget);
    expect(find.text('estimated / 100'), findsOneWidget);
  });

  testWidgets('missing ring data is shown as unavailable', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ProgressRing(
            label: 'Sleep',
            value: null,
            detail: 'No sleep-stage data',
            color: Colors.purple,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('—'), findsOneWidget);
    expect(find.text('No sleep-stage data'), findsOneWidget);
  });
}
