import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:via_app/src/history.dart';

void main() {
  test('history: limited in size, and an unreadable file is kept', () async {
    final dir = History.testDir = await Directory.systemTemp.createTemp('via_history_test');
    addTearDown(() => dir.delete(recursive: true));
    final maxText = History.maxText;
    History.maxText = 25;
    addTearDown(() => History.maxText = maxText);

    HistoryEntry note(int i, String body) =>
        HistoryEntry(id: '$i', kind: 'note', receivedAt: DateTime.utc(2026, 1, 1, 0, i), from: 'Phone', body: body);
    for (var i = 0; i < 4; i++) {
      await History.put(note(i, 'x' * 10), handled: true);
    }
    expect([for (final e in await History.entries()) e.id], ['3', '2']);
    await History.put(note(4, 'x' * 100), handled: true);
    expect([for (final e in await History.entries()) e.id], ['4']);

    await File(p.join(dir.path, 'history.json')).writeAsString('{"entries": [');
    await History.put(note(5, 'x'), handled: true);
    expect(await File(p.join(dir.path, 'history.json.corrupt')).readAsString(), '{"entries": [');
    expect([for (final e in await History.entries()) e.id], ['5']);
  });

  test('sent history: newest first, kept across reads, bounded, clearable', () async {
    History.testDir = await Directory.systemTemp.createTemp('via_history_test');
    addTearDown(() => History.testDir!.delete(recursive: true));

    SentEntry entry(int i, {String? error}) => SentEntry(
      id: '$i',
      kind: 'note',
      sentAt: DateTime.utc(2026, 1, 1).add(Duration(minutes: i)),
      to: ['dev1', '@ana'],
      toLabels: ['Phone', '@ana'],
      body: 'note $i',
      error: error,
    );

    await History.putSent(entry(0, error: 'The server answered 500'));
    await History.putSent(entry(1));
    final sent = await History.sent();
    expect([for (final e in sent) e.id], ['1', '0']);
    expect(sent.last.error, 'The server answered 500');
    expect(sent.first.toLabels, ['Phone', '@ana']);
    expect(sent.first.sentAt, DateTime.utc(2026, 1, 1, 0, 1));

    for (var i = 2; i < 510; i++) {
      await History.putSent(entry(i));
    }
    final bounded = await History.sent();
    expect(bounded.length, 500);
    expect(bounded.first.id, '509');

    await History.clearSent();
    expect(await History.sent(), isEmpty);
  });

  test('sent history: server status, delivery updates, and entries saved before them', () async {
    History.testDir = await Directory.systemTemp.createTemp('via_history_test');
    addTearDown(() => History.testDir!.delete(recursive: true));

    // An entry as saved before the push status fields existed.
    await File(p.join(History.testDir!.path, 'history.json')).writeAsString(
      jsonEncode({
        'entries': [],
        'handled': [],
        'sent': [
          {
            'id': 'old',
            'kind': 'link',
            'sent_at': '2026-01-01T00:00:00.000Z',
            'to': ['dev1'],
            'to_labels': ['Phone'],
            'url': 'https://x.com',
          },
        ],
      }),
    );
    final old = (await History.sent()).single;
    expect(old.pushId, isNull);
    expect(old.deliveries, isEmpty);
    expect(old.pending, isFalse);

    final names = {'dev1': 'Pixel'};
    final status = {
      'id': 'p1',
      'expires_at': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
      'deliveries': [
        {
          'device_id': 'dev1',
          'recipient': null,
          'state': 'delivered',
          'delivered_at': '2026-01-01T00:01:00Z',
          'acked_at': null,
        },
        {'device_id': null, 'recipient': 'bob', 'state': 'pending', 'delivered_at': null, 'acked_at': null},
      ],
    };
    await History.putSent(
      SentEntry(
        id: 'new',
        kind: 'note',
        sentAt: DateTime.now(),
        to: ['dev1', '@bob'],
        toLabels: ['Pixel', '@bob'],
        body: 'hi',
        pushId: status['id'] as String,
        expiresAt: DateTime.parse(status['expires_at'] as String),
        deliveries: [for (final d in status['deliveries'] as List) SentDelivery.fromStatus(d, names)],
      ),
    );
    var entry = (await History.sent()).first;
    expect(entry.pushId, 'p1');
    expect(entry.pending, isTrue);
    expect(
      [for (final d in entry.deliveries) '${d.label}: ${d.state}'],
      ['Pixel: delivered', '@bob: pending'],
    );
    expect(entry.deliveries.first.deliveredAt, DateTime.utc(2026, 1, 1, 0, 1));

    final kept = {for (final d in entry.deliveries) d.target: d.label};
    await History.updateSent('new', [
      SentDelivery.fromStatus({
        'device_id': 'dev1',
        'state': 'acked',
        'acked_at': '2026-01-01T00:02:00Z',
      }, kept),
      SentDelivery.fromStatus({'recipient': 'bob', 'state': 'acked'}, kept),
    ]);
    entry = (await History.sent()).first;
    expect([for (final d in entry.deliveries) '${d.label}: ${d.state}'], ['Pixel: acked', '@bob: acked']);
    expect(entry.deliveries.first.stateLabel, 'received');
    expect(entry.pending, isFalse);
    expect((await History.sent()).last.id, 'old');
  });
}
