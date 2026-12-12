import 'package:fastcat_support/src/assistance_progress.dart';
import 'package:fastcat_support/fastcat_support.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('different tasks share one progress model and updates replace by ID',
      () {
    final progress = FastCatAssistanceProgress();
    final state = <String, dynamic>{
      'requests': [
        {'id': 'a', 'created': 100, 'status': 'running'},
        {'id': 'b', 'created': 200, 'status': 'pending'}
      ]
    };
    expect(progress.merge(state), isTrue);
    expect(progress.merge(state), isFalse);
    expect(progress.rows.length, 2);
    progress.merge({
      'requests': [
        {'id': 'a', 'created': 100, 'status': 'succeeded'}
      ]
    });
    expect(progress.rows.length, 2);
    expect(progress.rows.first['status'], 'succeeded');
    expect(progress.created, 100);
    progress.merge({
      'repairs': [
        {'id': 'a', 'created': 300, 'status': 'unknown'}
      ]
    });
    expect(progress.rows.length, 3);
    expect(FastCatAssistanceProgress.ended('unknown'), isFalse);
    expect(FastCatAssistanceProgress.ended('failed'), isTrue);
    progress.clear();
    expect(progress.rows, isEmpty);
    expect(progress.created, isNull);
  });
  test('new batches have independent progress cards', () {
    final progress = FastCatAssistanceProgress();
    progress.merge({'requests': [
      {'id': '1', 'batchId': 'old', 'status': 'failed'},
      {'id': '2', 'batchId': 'current', 'status': 'pending'},
      {'id': '3', 'batchId': 'current', 'status': 'running'},
    ]});
    expect(progress.batches['current']!.length, 2);
    expect(progress.batches['old']!.single['status'], 'failed');
  });
  testWidgets(
      'one collapsed summary exposes separate results only when expanded',
      (tester) async {
    final rows = [
      {
        'id': 'a',
        'progressKey': 'requests:a',
        'capability': 'basic',
        'status': 'succeeded',
        'reason': 'First report'
      },
      {
        'id': 'b',
        'progressKey': 'requests:b',
        'capability': 'network',
        'status': 'running',
        'reason': 'Second report'
      }
    ];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FastCatAssistanceSummary(activities: rows, english: true))));
    expect(find.text('Diagnostics and repairs · Finished 1/2'), findsOneWidget);
    expect(find.text('App information · Completed'), findsNothing);
    await tester.tap(find.text('Diagnostics and repairs · Finished 1/2'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('App information · Completed'), findsOneWidget);
    expect(find.text('Network diagnostics · Collecting…'), findsOneWidget);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FastCatAssistanceSummary(activities: [
      rows.first,
      {...rows.last, 'status': 'failed'}
    ], english: true))));
    await tester.pump();
    expect(find.text('Diagnostics and repairs · Finished 2/2'), findsOneWidget);
    expect(find.textContaining('Needs attention 1'), findsOneWidget);
  });
}
