import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:via_native/via_native.dart';

/// Platform actions for received items.
class LocalActions {
  static Future<void> copyText(String text) async {
    if (Platform.isAndroid) {
      await ViaNative.copyText(text);
    } else {
      await Clipboard.setData(ClipboardData(text: text));
    }
  }

  static Future<bool> openUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('https') || uri.isScheme('http'))) return false;
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Moves a downloaded [temp] file into the Via folder in Downloads
  /// and returns where it ended up.
  static Future<String> saveDownload(File temp, String name, String mime) async {
    final safe = sanitizeFileName(name);
    if (Platform.isAndroid) {
      final uri = await ViaNative.saveToDownloads(temp.path, safe, mime);
      await temp.delete();
      return uri;
    }
    final downloads = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(downloads.path, 'Via'));
    await dir.create(recursive: true);
    final target = _unique(dir.path, safe);
    try {
      await temp.rename(target);
    } on FileSystemException {
      await temp.copy(target); // different volume
      await temp.delete();
    }
    if (Platform.isWindows) await markFromInternet(target);
    return target;
  }

  /// Adds Windows' "Mark of the Web", so SmartScreen and Office treat the file as a download.
  static Future<void> markFromInternet(String path) async {
    try {
      await File('$path:Zone.Identifier').writeAsString('[ZoneTransfer]\r\nZoneId=3\r\n');
    } on FileSystemException {
      // Only NTFS has room for it.
    }
  }

  static String _unique(String dir, String name) {
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    var candidate = p.join(dir, name);
    for (var i = 1; File(candidate).existsSync(); i++) {
      candidate = p.join(dir, '$base ($i)$ext');
    }
    return candidate;
  }

  static Future<bool> openFile(String location, String? mime) async {
    if (Platform.isAndroid) {
      return ViaNative.openFile(location, mime ?? '*/*');
    }
    if (!File(location).existsSync()) return false;
    if (runsCode(location)) return showInFolder(location);
    return launchUrl(Uri.file(location));
  }

  /// Whether opening the file on Windows can run what is in it. Those are only shown in their
  /// folder, so running one is always the user's own doing.
  static bool runsCode(String name) => _codeExtensions.contains(p.extension(name).toLowerCase());

  static final _codeExtensions = {
    for (final e
        in ('exe com scr pif bat cmd ps1 psm1 ps1xml psc1 vb vbs vbe js jse ws wsf wsh wsc sct hta '
                'msi msp mst msc msix msixbundle appx appxbundle appinstaller application appref-ms gadget '
                'cpl dll ocx sys drv reg inf lnk url scf library-ms search-ms settingcontent-ms '
                'chm hlp iso img vhd vhdx jar jnlp py pyw pyz rb pl sh ade adp mde xll wll rdp diagcab theme themepack')
            .split(' '))
      '.$e',
  };

  /// Shows the file in Explorer on Windows. On Android, opens the folder received files
  /// are saved to, since the file itself can't be highlighted.
  static Future<bool> showInFolder(String location) async {
    if (Platform.isAndroid) return ViaNative.showDownloadsFolder();
    if (Platform.isWindows) await Process.start('explorer.exe', ['/select,', location]);
    return true;
  }

  /// A file name that is safe on Windows and Android: no path separators, reserved
  /// characters or reserved names, and not too long.
  static String sanitizeFileName(String name) {
    // Direction marks can make "gpj.exe" look like "exe.jpg".
    var s = name.replaceAll(RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '');
    s = s.replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), '_').trim();
    s = s.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
    if (s.isEmpty) s = 'file';
    final stem = p.basenameWithoutExtension(s).toUpperCase();
    if (RegExp(r'^(CON|PRN|AUX|NUL|COM\d|LPT\d)$').hasMatch(stem)) s = '_$s';
    if (s.length > 180) {
      final ext = p.extension(s);
      s = s.substring(0, 180 - (ext.length > 20 ? 0 : ext.length)) + (ext.length > 20 ? '' : ext);
    }
    return s;
  }
}
