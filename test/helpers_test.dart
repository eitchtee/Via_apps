import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:via_app/src/api.dart';
import 'package:via_app/src/platform.dart';
import 'package:via_app/src/sender.dart';

void main() {
  test('normalizeServerUrl', () {
    expect(normalizeServerUrl(' via.example.com/ '), 'https://via.example.com');
    expect(normalizeServerUrl('http://10.0.0.2:8080//'), 'http://10.0.0.2:8080');
  });

  test('shared text: a lone URL or "title + URL" is a link, anything else is text', () {
    expect(extractLink('https://example.com/x?y=1'), 'https://example.com/x?y=1');
    expect(extractLink('  https://example.com  '), 'https://example.com');
    expect(extractLink('Cool article https://example.com/a'), 'https://example.com/a');
    expect(extractLink('just some text'), isNull);
    expect(extractLink('two https://a.com and https://b.com'), isNull);
    expect(extractLink('example.com'), isNull);
    expect(extractLink('Cool article: https://example.com/a.'), 'https://example.com/a');
  });

  test('links in text', () {
    List<String> urls(String text) => [for (final l in findLinks(text)) l.url];
    expect(urls('see https://example.com/a.'), ['https://example.com/a']);
    expect(urls('(https://en.wikipedia.org/wiki/Foo_(bar))'), ['https://en.wikipedia.org/wiki/Foo_(bar)']);
    expect(urls('two https://a.com and http://b.org/x?y=1, ok'), ['https://a.com', 'http://b.org/x?y=1']);
    expect(urls('ftp://x.com and example.com'), isEmpty);
    final link = findLinks('go to https://x.com!').single;
    expect('go to https://x.com!'.substring(link.start, link.end), 'https://x.com');
    expect(singleLink('only https://one.com here'), 'https://one.com');
    expect(singleLink('https://a.com https://b.com'), isNull);
  });

  test('only the server saying the token is invalid signs out', () {
    expect(ApiException(401, 'invalid_token', '').isUnauthorized, isTrue);
    expect(ApiException(401, 'http_error', '').isUnauthorized, isFalse);
  });

  test('received files are marked as downloaded on Windows', () async {
    final dir = await Directory.systemTemp.createTemp('via_mark_test');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}\\a.txt';
    await File(path).writeAsString('hello');
    await LocalActions.markFromInternet(path);
    expect(await File('$path:Zone.Identifier').readAsString(), contains('ZoneId=3'));
    expect(await File(path).readAsString(), 'hello');
  }, skip: !Platform.isWindows);

  test('http servers count as unencrypted, except on this device', () {
    expect(isUnencrypted('http://192.168.1.5:8080'), isTrue);
    expect(isUnencrypted('http://localhost.example.com'), isTrue);
    expect(isUnencrypted('https://via.example.com'), isFalse);
    expect(isUnencrypted('http://localhost:8080'), isFalse);
    expect(isUnencrypted('http://127.0.0.1:8080'), isFalse);
  });

  test('programs and scripts are not opened', () {
    expect(LocalActions.runsCode(r'C:\Downloads\Via\setup.EXE'), isTrue);
    expect(LocalActions.runsCode('photo.jpg.js'), isTrue);
    expect(LocalActions.runsCode('report.pdf'), isFalse);
  });

  test('sanitizeFileName', () {
    expect(LocalActions.sanitizeFileName('../../etc/passwd'), '_.._etc_passwd');
    expect(LocalActions.sanitizeFileName('a<b>:c.txt'), 'a_b__c.txt');
    expect(LocalActions.sanitizeFileName('CON.txt'), '_CON.txt');
    expect(LocalActions.sanitizeFileName('photo\u202egpj.exe'), 'photogpj.exe');
    expect(LocalActions.sanitizeFileName('...'), 'file');
    expect(LocalActions.sanitizeFileName('report. '), 'report');
    expect(LocalActions.sanitizeFileName('${'x' * 300}.pdf').length, 180);
  });

  test('formatSize', () {
    expect(formatSize(512), '512 B');
    expect(formatSize(1536), '1.5 KB');
    expect(formatSize(300 * 1024 * 1024), '300 MB');
  });
}
