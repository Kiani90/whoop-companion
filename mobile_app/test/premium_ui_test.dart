// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/ui/theme/app_theme.dart';
import 'package:whoop_companion/ui/widgets/premium_components.dart';

void main() {
  test('dark glass theme uses the expected base colors', () {
    expect(AppTheme.dark.scaffoldBackgroundColor, AppTheme.background);
    expect(AppTheme.dark.cardTheme.color, AppTheme.surface);
  });

  testWidgets('segmented pills update their selected value', (tester) async {
    var selected = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: Center(
              child: SegmentPills<int>(
                options: const [
                  SegmentOption(0, 'Vitals'),
                  SegmentOption(1, 'Sleep'),
                ],
                selected: selected,
                onSelected: (value) => setState(() => selected = value),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Sleep'));
    await tester.pumpAndSettle();

    expect(selected, 1);
    expect(
      tester
          .widget<ChoiceChip>(
            find.widgetWithText(ChoiceChip, 'Sleep'),
          )
          .selected,
      isTrue,
    );
  });

  testWidgets('strap status pill displays live status and opens controls',
      (tester) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: StrapStatusPill(
            connected: true,
            heartRate: 147,
            batteryPercent: 83,
            onTap: () => opened = true,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('147 bpm'), findsOneWidget);
    expect(find.text('83%'), findsOneWidget);
    await tester.tap(find.byType(StrapStatusPill));
    expect(opened, isTrue);
  });
}
