import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:via_native/via_native.dart';

/// A received item, as kept in the local history.
class HistoryEntry {
  HistoryEntry({
    required this.id,
    required this.kind,
    required this.receivedAt,
    required this.from,
    this.fromContact = false,
    this.title,
    this.body,
    this.url,
    this.fileName,
    this.fileMime,
    this.fileSize,
    this.location,
    this.status = 'ok',
    this.error,
    this.attempts = 0,
  });

  factory HistoryEntry.fromJson(Map<String, dynamic> j) => HistoryEntry(
    id: j['id'] as String,
    kind: j['kind'] as String,
    receivedAt: DateTime.parse(j['received_at'] as String),
    from: j['from'] as String? ?? '',
    fromContact: j['from_contact'] as bool? ?? false,
    title: j['title'] as String?,
    body: j['body'] as String?,
    url: j['url'] as String?,
    fileName: j['file_name'] as String?,
    fileMime: j['file_mime'] as String?,
    fileSize: j['file_size'] as int?,
    location: j['location'] as String?,
    status: j['status'] as String? ?? 'ok',
    error: j['error'] as String?,
    attempts: j['attempts'] as int? ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'received_at': receivedAt.toUtc().toIso8601String(),
    'from': from,
    'from_contact': fromContact,
    'title': title,
    'body': body,
    'url': url,
    'file_name': fileName,
    'file_mime': fileMime,
    'file_size': fileSize,
    'location': location,
    'status': status,
    'error': error,
    'attempts': attempts,
  };

  final String id;
  final String kind;
  final DateTime receivedAt;

  /// Device name, or `@username` for a contact.
  final String from;
  final bool fromContact;
  final String? title;
  final String? body;
  final String? url;
  final String? fileName;
  final String? fileMime;
  final int? fileSize;

  /// Where a file was saved: a path on Windows, a content URI on Android.
  final String? location;

  /// `ok`, `failed` (will be retried) or `gone` (the file expired or was recalled).
  final String status;
  final String? error;

  /// Failed downloads so far.
  final int attempts;
}

/// A push this client sent (or failed to send), as kept in the local history.
class SentEntry {
  SentEntry({
    required this.id,
    required this.kind,
    required this.sentAt,
    required this.to,
    required this.toLabels,
    this.title,
    this.body,
    this.url,
    this.fileNames = const [],
    this.error,
    this.pushId,
    this.expiresAt,
    this.deliveries = const [],
  });

  factory SentEntry.fromJson(Map<String, dynamic> j) => SentEntry(
    id: j['id'] as String,
    kind: j['kind'] as String,
    sentAt: DateTime.parse(j['sent_at'] as String),
    to: (j['to'] as List).cast<String>(),
    toLabels: (j['to_labels'] as List).cast<String>(),
    title: j['title'] as String?,
    body: j['body'] as String?,
    url: j['url'] as String?,
    fileNames: (j['file_names'] as List?)?.cast<String>() ?? const [],
    error: j['error'] as String?,
    pushId: j['push_id'] as String?,
    expiresAt: j['expires_at'] == null ? null : DateTime.parse(j['expires_at'] as String),
    deliveries: [
      for (final d in j['deliveries'] as List? ?? const []) SentDelivery.fromJson(d as Map<String, dynamic>),
    ],
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'sent_at': sentAt.toUtc().toIso8601String(),
    'to': to,
    'to_labels': toLabels,
    'title': title,
    'body': body,
    'url': url,
    'file_names': fileNames,
    'error': error,
    'push_id': pushId,
    'expires_at': expiresAt?.toUtc().toIso8601String(),
    'deliveries': [for (final d in deliveries) d.toJson()],
  };

  SentEntry withDeliveries(List<SentDelivery> deliveries) => SentEntry.fromJson({
    ...toJson(),
    'deliveries': [for (final d in deliveries) d.toJson()],
  });

  /// Still worth asking the server about: not expired, and someone hasn't acked it yet.
  bool get pending =>
      pushId != null &&
      expiresAt != null &&
      expiresAt!.isAfter(DateTime.now()) &&
      deliveries.any((d) => d.state == 'pending' || d.state == 'delivered');

  final String id;

  /// `link`, `note` or `file`.
  final String kind;
  final DateTime sentAt;

  /// Device ids and `@username`s, and their names as they were when sent.
  final List<String> to;
  final List<String> toLabels;
  final String? title;
  final String? body;
  final String? url;
  final List<String> fileNames;

  /// The message shown when the send failed; null when it was sent.
  final String? error;

  /// From the server's PushStatus, when the send succeeded.
  final String? pushId;
  final DateTime? expiresAt;
  final List<SentDelivery> deliveries;
}

/// One delivery of a sent push, as the server last reported it.
class SentDelivery {
  SentDelivery({
    required this.target,
    required this.label,
    required this.state,
    this.deliveredAt,
    this.ackedAt,
  });

  /// From a PushStatus delivery. [names] maps targets (device ids, `@username`s) to labels.
  factory SentDelivery.fromStatus(Map<String, dynamic> j, Map<String, String> names) {
    final target = j['recipient'] != null ? '@${j['recipient']}' : '${j['device_id']}';
    return SentDelivery(
      target: target,
      label: names[target] ?? target,
      state: j['state'] as String,
      deliveredAt: j['delivered_at'] == null ? null : DateTime.parse(j['delivered_at'] as String),
      ackedAt: j['acked_at'] == null ? null : DateTime.parse(j['acked_at'] as String),
    );
  }

  factory SentDelivery.fromJson(Map<String, dynamic> j) => SentDelivery(
    target: j['target'] as String,
    label: j['label'] as String,
    state: j['state'] as String,
    deliveredAt: j['delivered_at'] == null ? null : DateTime.parse(j['delivered_at'] as String),
    ackedAt: j['acked_at'] == null ? null : DateTime.parse(j['acked_at'] as String),
  );

  Map<String, dynamic> toJson() => {
    'target': target,
    'label': label,
    'state': state,
    'delivered_at': deliveredAt?.toUtc().toIso8601String(),
    'acked_at': ackedAt?.toUtc().toIso8601String(),
  };

  /// A device id, or `@username` for a contact.
  final String target;
  final String label;

  /// `pending`, `delivered`, `acked` or `expired`, as the server says it.
  final String state;

  /// [state] in the words the browser extension uses.
  String get stateLabel => switch (state) {
    'pending' => 'queued',
    'acked' => 'received',
    _ => state,
  };
  final DateTime? deliveredAt;
  final DateTime? ackedAt;
}

/// The history file. Also remembers handled item ids, so an item whose ack got lost
/// isn't handled twice. Background isolates write it too, so every change re-reads it.
class History {
  static const _maxEntries = 500;
  static const _maxHandled = 2000;

  /// Characters of text kept in each list. The whole file is read and written at once.
  @visibleForTesting
  static int maxText = 4 * 1024 * 1024;
  static final _changes = StreamController<void>.broadcast();
  static Future<void> _queue = Future.value();

  /// Fires when this isolate changes the history.
  static Stream<void> get changes => _changes.stream;

  @visibleForTesting
  static Directory? testDir;

  static Future<File> _file() async {
    final dir = testDir ?? await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'history.json'));
  }

  static Future<Map<String, dynamic>> _read() async {
    final file = await _file();
    if (await file.exists()) {
      final text = await file.readAsString();
      try {
        return jsonDecode(text) as Map<String, dynamic>;
      } catch (_) {
        // The next write replaces the file: keep what is there.
        await file.copy('${file.path}.corrupt');
      }
    }
    return {'entries': [], 'handled': [], 'sent': []};
  }

  /// The newest entries that fit the limits, and always at least one.
  static List<dynamic> _newest(Iterable<dynamic> entries) {
    var text = 0;
    var count = 0;
    return entries.take(_maxEntries).takeWhile((e) {
      text += (e['body'] as String? ?? '').length;
      return count++ == 0 || text <= maxText;
    }).toList();
  }

  static Future<void> _write(Map<String, dynamic> data) async {
    final file = await _file();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    await tmp.rename(file.path);
  }

  static Future<T> _locked<T>(Future<T> Function() fn) {
    final result = _queue.then((_) => Platform.isAndroid ? ViaNative.withLock('history', fn) : fn());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  static Future<List<HistoryEntry>> entries() async {
    final data = await _read();
    return [for (final e in data['entries'] as List) HistoryEntry.fromJson(e as Map<String, dynamic>)];
  }

  static Future<bool> isHandled(String id) async => ((await _read())['handled'] as List).contains(id);

  /// Adds or replaces an entry. [handled] marks the item id as done.
  static Future<void> put(HistoryEntry entry, {required bool handled}) => _locked(() async {
    final data = await _read();
    final entries = (data['entries'] as List).where((e) => e['id'] != entry.id).toList()
      ..insert(0, entry.toJson());
    data['entries'] = _newest(entries);
    if (handled) {
      final ids = (data['handled'] as List)
        ..remove(entry.id)
        ..add(entry.id);
      data['handled'] = ids.length > _maxHandled ? ids.sublist(ids.length - _maxHandled) : ids;
    }
    await _write(data);
    _changes.add(null);
  });

  static Future<HistoryEntry?> get(String id) async {
    for (final e in await entries()) {
      if (e.id == id) return e;
    }
    return null;
  }

  static Future<void> remove(String id) => _locked(() async {
    final data = await _read();
    data['entries'] = (data['entries'] as List).where((e) => e['id'] != id).toList();
    await _write(data);
    _changes.add(null);
  });

  static Future<void> clear() => _locked(() async {
    final data = await _read();
    data['entries'] = [];
    await _write(data);
    _changes.add(null);
  });

  static Future<List<SentEntry>> sent() async => [
    for (final e in (await _read())['sent'] as List? ?? const [])
      SentEntry.fromJson(e as Map<String, dynamic>),
  ];

  static Future<void> putSent(SentEntry entry) => _locked(() async {
    final data = await _read();
    data['sent'] = _newest([entry.toJson(), ...data['sent'] as List? ?? const []]);
    await _write(data);
    _changes.add(null);
  });

  /// Replaces the deliveries of the sent entry [id], if it is still there.
  static Future<void> updateSent(String id, List<SentDelivery> deliveries) => _locked(() async {
    final data = await _read();
    data['sent'] = [
      for (final e in data['sent'] as List? ?? const [])
        e['id'] == id ? SentEntry.fromJson(e as Map<String, dynamic>).withDeliveries(deliveries).toJson() : e,
    ];
    await _write(data);
    _changes.add(null);
  });

  static Future<void> clearSent() => _locked(() async {
    final data = await _read();
    data['sent'] = [];
    await _write(data);
    _changes.add(null);
  });

  static Future<void> wipe() => _locked(() async {
    await _write({'entries': [], 'handled': [], 'sent': []});
    final corrupt = File('${(await _file()).path}.corrupt');
    if (await corrupt.exists()) await corrupt.delete();
    _changes.add(null);
  });
}
