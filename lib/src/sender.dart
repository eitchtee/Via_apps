import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:via_native/via_native.dart';

import 'api.dart';
import 'config.dart';
import 'history.dart';
import 'models.dart';
import 'notify.dart';

enum SendKind { link, file, text }

class OutgoingFile {
  OutgoingFile(this.path, this.name, this.size, {String? mime}) : mime = mime ?? mimeFor(name);
  final String path;
  final String name;
  final int size;
  final String mime;
}

/// Loads send targets and sends.
class Sender {
  /// The user left while something was being sent. Never true in headless engines.
  static bool get _uiHidden => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused => true,
    _ => false,
  };

  /// Your other devices, then accepted contacts. On Android, also refreshes the share
  /// sheet's direct targets with them.
  static Future<List<Target>> targets(Account account) async {
    final api = account.api();
    final List<Target> targets;
    try {
      final devices = await api.devices();
      final contacts = await api.contacts().catchError((_) => <Contact>[]);
      targets = [
        for (final d in devices)
          if (!d.current && d.id != account.deviceId) Target.device(d),
        for (final c in contacts) Target.contact(c),
      ];
    } finally {
      api.close();
    }
    if (Platform.isAndroid) {
      await _publishShareTargets(
        targets,
      ).catchError((Object e) => debugPrint('Could not publish share targets: $e'));
    }
    return targets;
  }

  /// The last used targets come first, as the share sheet shows only a few.
  static Future<void> _publishShareTargets(List<Target> targets) async {
    final last = await lastTargets();
    final ordered = [
      for (final id in last) ...targets.where((t) => t.id == id),
      ...targets.where((t) => !last.contains(t.id)),
    ];
    await ViaNative.setShareTargets([for (final t in ordered) ShareTarget(t.id, t.label, t.type)]);
  }

  static Future<List<String>> lastTargets() async =>
      (await Prefs.getString('last_targets'))?.split(',').where((s) => s.isNotEmpty).toList() ?? [];

  static Future<void> rememberTargets(List<String> ids) async {
    await Prefs.setString('last_targets', ids.join(','));
    if (Platform.isAndroid) await ViaNative.reportShareTargetUsed(ids).catchError((_) {});
  }

  /// Sends one item. For files, [onProgress] reports the overall fraction (0..1).
  /// Every send, sent or failed, is kept in the history; [labels] names the targets there.
  static Future<void> send(
    Account account,
    SendKind kind,
    List<String> to, {
    String? text,
    String? title,
    List<OutgoingFile> files = const [],
    Map<String, String> labels = const {},
    void Function(double progress, int index)? onProgress,
  }) async {
    final api = account.api();
    final names = {...labels};
    final keepAlive = Platform.isAndroid && kind == SendKind.file;
    if (keepAlive) await ViaNative.setUploading(true);
    // One record per push: its file names, the server's PushStatus, or the error shown.
    final pushes = <(List<String>, dynamic, String?)>[];
    try {
      try {
        switch (kind) {
          case SendKind.link:
            pushes.add((const [], await api.sendLink(normalizeLink(text!), to, title: title), null));
          case SendKind.text:
            pushes.add((const [], await api.sendNote(text!, to, title: title), null));
          case SendKind.file:
            final total = files.fold<int>(0, (sum, f) => sum + f.size);
            var done = 0;
            for (final (i, f) in files.indexed) {
              final status = await api.sendFile(
                File(f.path),
                f.name,
                f.mime,
                to,
                onProgress: (sent, _) => onProgress?.call(total == 0 ? 1 : (done + sent) / total, i),
              );
              pushes.add(([f.name], status, null));
              done += f.size;
            }
        }
      } catch (e) {
        // The file that failed and the ones never tried share one failed record.
        final unsent = [for (final f in files.skip(pushes.length)) f.name];
        final message = e is ApiException ? e.message : 'Could not send: $e';
        pushes.add((unsent, null, message));
        if (_uiHidden) await Notify.message('Could not send ${unsent.join(', ')}', message).catchError((_) {});
        rethrow;
      }
      // Tasker passes bare device ids: name them from the device list.
      if (to.any((id) => !id.startsWith('@') && !names.containsKey(id))) {
        try {
          for (final d in await api.devices()) {
            names.putIfAbsent(d.id, () => d.name);
          }
        } catch (e) {
          debugPrint('Could not load device names: $e');
        }
      }
    } finally {
      api.close();
      try {
        final now = DateTime.now();
        for (final (i, (fileNames, status, error)) in pushes.indexed) {
          final s = status is Map<String, dynamic> ? status : null;
          await History.putSent(
            SentEntry(
              id: '${now.microsecondsSinceEpoch}-$i',
              kind: switch (kind) {
                SendKind.link => 'link',
                SendKind.text => 'note',
                SendKind.file => 'file',
              },
              sentAt: now,
              to: to,
              toLabels: [for (final id in to) names[id] ?? id],
              title: title,
              body: kind == SendKind.text ? text : null,
              url: kind == SendKind.link && text != null ? normalizeLink(text) : null,
              fileNames: fileNames,
              error: error,
              pushId: s?['id'] as String?,
              expiresAt: s?['expires_at'] == null ? null : DateTime.parse(s!['expires_at'] as String),
              deliveries: [
                for (final d in s?['deliveries'] as List? ?? const [])
                  SentDelivery.fromStatus(d as Map<String, dynamic>, names),
              ],
            ),
          );
        }
      } catch (e) {
        // The send's outcome stands even if keeping a record of it fails.
        debugPrint('Could not save sent history: $e');
      }
      if (keepAlive) await ViaNative.setUploading(false);
    }
  }
}

/// Asks the server for the latest deliveries of sent pushes still in flight. On any
/// error (404 once the server forgets a push) an entry keeps its last known state.
Future<void> refreshSent(Account account) async {
  final pending = (await History.sent()).where((e) => e.pending).toList();
  if (pending.isEmpty) return;
  final api = account.api();
  try {
    for (final e in pending) {
      try {
        final status = await api.push(e.pushId!) as Map<String, dynamic>;
        final names = {for (final d in e.deliveries) d.target: d.label};
        await History.updateSent(e.id, [
          for (final d in status['deliveries'] as List)
            SentDelivery.fromStatus(d as Map<String, dynamic>, names),
        ]);
      } catch (err) {
        debugPrint('Could not refresh sent push ${e.pushId}: $err');
      }
    }
  } finally {
    api.close();
  }
}

/// A single http(s) URL, possibly surrounded by whitespace, counts as a link.
bool looksLikeLink(String text) {
  final t = text.trim();
  if (t.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(t);
  return uri != null && (uri.isScheme('http') || uri.isScheme('https')) && uri.host.isNotEmpty;
}

/// Finds the URL in shared text like "Some title https://example.com".
String? extractLink(String text) {
  if (looksLikeLink(text)) return text.trim();
  final links = findLinks(text);
  if (links.length != 1) return null;
  final rest = text.replaceFirst(links.single.url, '').trim();
  // Only when the rest is short, like a page title; otherwise it's text with a link in it.
  return rest.length <= 200 && !rest.contains('\n\n') ? links.single.url : null;
}

typedef FoundLink = ({String url, int start, int end});

final _urlPattern = RegExp(r'\bhttps?://[^\s<>"]+', caseSensitive: false);

/// The http(s) URLs in [text], without trailing punctuation like "see https://x.com."
/// Received text stays text; this only makes the links in it tappable.
List<FoundLink> findLinks(String text) => [
  for (final m in _urlPattern.allMatches(text))
    if (_trimUrl(m.group(0)!) case final url when looksLikeLink(url))
      (url: url, start: m.start, end: m.start + url.length),
];

/// The single URL in [text], or null when it has none or several.
String? singleLink(String text) {
  final links = findLinks(text);
  return links.length == 1 ? links.single.url : null;
}

/// Drops punctuation that ends a sentence, and a ")" or "]" that closes a bracket around the URL.
String _trimUrl(String url) {
  int count(String ch) => ch.allMatches(url).length;
  while (url.isNotEmpty) {
    final last = url[url.length - 1];
    final drop =
        '.,;:!?\'"*'.contains(last) ||
        (last == ')' && count('(') < count(')')) ||
        (last == ']' && count('[') < count(']'));
    if (!drop) break;
    url = url.substring(0, url.length - 1);
  }
  return url;
}

String normalizeLink(String input) {
  final t = input.trim();
  return t.contains('://') ? t : 'https://$t';
}

String mimeFor(String name) => switch (p.extension(name).toLowerCase()) {
  '.jpg' || '.jpeg' => 'image/jpeg',
  '.png' => 'image/png',
  '.gif' => 'image/gif',
  '.webp' => 'image/webp',
  '.heic' => 'image/heic',
  '.svg' => 'image/svg+xml',
  '.mp4' => 'video/mp4',
  '.mov' => 'video/quicktime',
  '.webm' => 'video/webm',
  '.mkv' => 'video/x-matroska',
  '.mp3' => 'audio/mpeg',
  '.m4a' => 'audio/mp4',
  '.ogg' => 'audio/ogg',
  '.wav' => 'audio/wav',
  '.pdf' => 'application/pdf',
  '.zip' => 'application/zip',
  '.txt' => 'text/plain',
  '.csv' => 'text/csv',
  '.json' => 'application/json',
  '.apk' => 'application/vnd.android.package-archive',
  '.doc' => 'application/msword',
  '.docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  '.xls' => 'application/vnd.ms-excel',
  '.xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  '.ppt' => 'application/vnd.ms-powerpoint',
  '.pptx' => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  _ => 'application/octet-stream',
};

String formatSize(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return unit == 0 ? '$bytes B' : '${size.toStringAsFixed(size < 10 ? 1 : 0)} ${units[unit]}';
}
