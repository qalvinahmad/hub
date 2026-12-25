import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'adb.dart';
import 'phone.dart';

/// An entry of the APK's zip directory.
class ApkEntry {
  ApkEntry(this.name, this.compressed, this.size);

  final String name;

  /// Bytes it takes inside the APK.
  final int compressed;
  final int size;
}

/// What hub reads from an APK file.
class ApkFile {
  ApkFile(this.size, this.sha256, this.entries, this.signers);

  final int size;
  final String sha256;
  final List<ApkEntry> entries;

  /// SHA-256 of each signing certificate (APK Signature Scheme v2 and v3).
  final List<String> signers;

  /// Processor types with native code.
  List<String> get abis => {
    for (final e in entries)
      if (e.name.startsWith('lib/') && e.name.split('/').length == 3)
        e.name.split('/')[1],
  }.toList()..sort();

  /// Bytes in the APK per part.
  Map<String, int> get parts {
    final result = <String, int>{};
    for (final e in entries) {
      final part = switch (e.name) {
        final n when n.startsWith('lib/') => 'native ${n.split('/')[1]}',
        final n when n.startsWith('assets/flutter_assets/') => 'flutter assets',
        final n when n.startsWith('assets/') => 'assets',
        final n when n.endsWith('.dex') => 'dex',
        final n when n.startsWith('res/') || n == 'resources.arsc' =>
          'resources',
        _ => 'other',
      };
      result[part] = (result[part] ?? 0) + e.compressed;
    }
    return Map.fromEntries(
      result.entries.toList()..sort((a, b) => b.value.compareTo(a.value)),
    );
  }

  List<ApkEntry> get largest =>
      (entries.toList()..sort((a, b) => b.compressed.compareTo(a.compressed)))
          .take(8)
          .toList();

  static Future<ApkFile> read(File file) async {
    final digest = await crypto.sha256.bind(file.openRead()).first;
    final reader = file.openSync();
    try {
      final size = reader.lengthSync();
      Uint8List at(int offset, int length) {
        if (offset < 0 || length < 0 || offset + length > size) {
          throw DeviceException('${file.path} is not a complete APK.');
        }
        reader.setPositionSync(offset);
        return reader.readSync(length);
      }

      // The end record is the last 22 bytes plus an optional comment.
      final tailLength = size < 65557 ? size : 65557;
      final tail = at(size - tailLength, tailLength);
      final tailData = ByteData.sublistView(tail);
      var end = tail.length - 22;
      while (end >= 0 && tailData.getUint32(end, Endian.little) != 0x06054b50) {
        end--;
      }
      if (end < 0) throw DeviceException('${file.path} is not an APK.');
      final directorySize = tailData.getUint32(end + 12, Endian.little);
      final directoryOffset = tailData.getUint32(end + 16, Endian.little);

      return ApkFile(
        size,
        '$digest',
        _readDirectory(at(directoryOffset, directorySize)),
        _readSigners(directoryOffset, at),
      );
    } on RangeError {
      throw DeviceException('${file.path} is damaged.');
    } finally {
      reader.closeSync();
    }
  }
}

List<ApkEntry> _readDirectory(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final entries = <ApkEntry>[];
  var i = 0;
  while (i + 46 <= bytes.length &&
      data.getUint32(i, Endian.little) == 0x02014b50) {
    final nameLength = data.getUint16(i + 28, Endian.little);
    entries.add(
      ApkEntry(
        utf8.decode(
          bytes.sublist(i + 46, i + 46 + nameLength),
          allowMalformed: true,
        ),
        data.getUint32(i + 20, Endian.little),
        data.getUint32(i + 24, Endian.little),
      ),
    );
    i +=
        46 +
        nameLength +
        data.getUint16(i + 30, Endian.little) +
        data.getUint16(i + 32, Endian.little);
  }
  return entries;
}

/// Reads the certificates from the APK Signing Block, which sits right
/// before the zip directory. Verifying the signature is left to Android.
List<String> _readSigners(
  int directoryOffset,
  Uint8List Function(int offset, int length) at,
) {
  if (directoryOffset < 32) return const [];
  final footer = at(directoryOffset - 24, 24);
  if (latin1.decode(footer.sublist(8)) != 'APK Sig Block 42') return const [];
  final blockSize = ByteData.sublistView(footer).getUint64(0, Endian.little);
  final pairs = _Slice(at(directoryOffset - blockSize, blockSize - 24));

  final signers = <String>{};
  while (pairs.remaining >= 12) {
    final pair = pairs.take(pairs.uint64());
    final id = pair.uint32();
    // Signature Scheme v2, v3 and v3.1.
    if (id != 0x7109871a && id != 0xf05368c0 && id != 0x1b93ad61) continue;
    final list = pair.prefixed();
    while (list.remaining > 0) {
      final signedData = list.prefixed().prefixed();
      signedData.prefixed(); // digests
      final certificates = signedData.prefixed();
      if (certificates.remaining > 0) {
        signers.add('${crypto.sha256.convert(certificates.prefixed().rest)}');
      }
    }
  }
  return signers.toList();
}

class _Slice {
  _Slice(this._bytes) : _data = ByteData.sublistView(_bytes);

  final Uint8List _bytes;
  final ByteData _data;
  var _position = 0;

  int get remaining => _bytes.length - _position;
  Uint8List get rest => Uint8List.sublistView(_bytes, _position);

  int uint32() {
    final value = _data.getUint32(_position, Endian.little);
    _position += 4;
    return value;
  }

  int uint64() {
    final value = _data.getUint64(_position, Endian.little);
    _position += 8;
    return value;
  }

  _Slice take(int length) {
    final slice = _Slice(
      Uint8List.sublistView(_bytes, _position, _position + length),
    );
    _position += length;
    return slice;
  }

  _Slice prefixed() => take(uint32());
}

/// What Android reports about an installed app.
class InstalledApp {
  InstalledApp({
    required this.versionName,
    required this.versionCode,
    required this.minSdk,
    required this.targetSdk,
    required this.abi,
    required this.debuggable,
    required this.firstInstall,
    required this.lastUpdate,
    required this.permissions,
  });

  final String? versionName, versionCode, minSdk, targetSdk, abi;
  final bool debuggable;
  final String? firstInstall, lastUpdate;

  /// Permission name to granted. Null for a requested permission whose state
  /// Android does not list.
  final Map<String, bool?> permissions;

  Map<String, Object?> toJson() => {
    'versionName': versionName,
    'versionCode': versionCode,
    'minSdk': minSdk,
    'targetSdk': targetSdk,
    'abi': abi,
    'debuggable': debuggable,
    'firstInstall': firstInstall,
    'lastUpdate': lastUpdate,
    'permissions': {
      for (final e in permissions.entries)
        e.key: switch (e.value) {
          true => 'granted',
          false => 'not granted',
          null => 'requested',
        },
    },
  };
}

/// Parses `dumpsys package <package>`, or returns null when it is not
/// installed.
InstalledApp? parsePackageDump(String dump, String package) {
  final start = dump.indexOf(
    RegExp('^\\s*Package \\[${RegExp.escape(package)}\\]', multiLine: true),
  );
  if (start < 0) return null;
  final next = dump.indexOf(
    RegExp(r'^\s*Package \[', multiLine: true),
    start + 12,
  );
  final block = dump.substring(start, next < 0 ? dump.length : next);
  String? field(String name) {
    final value = RegExp(
      '\\b$name=(.*?)(?=\\s\\w+=|\\s*\$)',
      multiLine: true,
    ).firstMatch(block)?[1]?.trim();
    return value == null || value.isEmpty || value == 'null' ? null : value;
  }

  final permissions = <String, bool?>{};
  final requested = RegExp(
    r'requested permissions:\n((?:\s+[\w.]+(?::.*)?\n)+)',
  ).firstMatch(block);
  for (final m in RegExp(
    r'^\s+([\w]+(?:\.\w+)+)',
    multiLine: true,
  ).allMatches(requested?[1] ?? '')) {
    permissions[m[1]!] = null;
  }
  for (final m in RegExp(
    r'^\s+([\w.]+): granted=(true|false)',
    multiLine: true,
  ).allMatches(block)) {
    permissions[m[1]!] = m[2] == 'true';
  }

  return InstalledApp(
    versionName: field('versionName'),
    versionCode: field('versionCode'),
    minSdk: field('minSdk'),
    targetSdk: field('targetSdk'),
    abi: field('primaryCpuAbi'),
    debuggable: RegExp(r'[fF]lags=\[[^\]]*\bDEBUGGABLE\b').hasMatch(block),
    firstInstall: field('firstInstallTime'),
    lastUpdate: field('lastUpdateTime'),
    permissions: permissions,
  );
}

/// Describes the installed [package] and compares it with [localBuild].
///
/// The APK is only copied from the phone when it differs from the local
/// build, because the copy is then the only way to look inside.
Future<Map<String, Object?>> inspectApp(
  Phone phone,
  String package, {
  File? localBuild,
}) async {
  checkPackageName(package);
  final app = parsePackageDump(
    await phone.shell('dumpsys package $package'),
    package,
  );
  if (app == null) {
    throw DeviceException('${phone.name}: $package is not installed.');
  }
  final paths = [
    for (final line in const LineSplitter().convert(
      await phone.shell('pm path $package'),
    ))
      if (line.startsWith('package:')) line.substring('package:'.length).trim(),
  ];
  final hashes = <String, String>{};
  for (final path in paths) {
    final output = await phone.shell('sha256sum ${shellQuote(path)}');
    hashes[path] = output.trim().split(RegExp(r'\s+')).first;
  }
  final base =
      paths.where((path) => path.endsWith('/base.apk')).firstOrNull ??
      paths.firstOrNull;

  final local = localBuild != null && localBuild.existsSync()
      ? await ApkFile.read(localBuild)
      : null;
  final matches = local != null && hashes[base] == local.sha256;

  ApkFile? installed = matches ? local : null;
  if (installed == null && base != null) {
    final temp = await Directory.systemTemp.createTemp('hub_apk_');
    try {
      final copy = File('${temp.path}/base.apk');
      final pull = await phone.adb([
        'pull',
        base,
        copy.path,
      ], timeout: const Duration(minutes: 5));
      if (pull.ok) installed = await ApkFile.read(copy);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  return {
    'package': package,
    ...app.toJson(),
    'files': [
      for (final path in paths)
        {'name': path.split('/').last, 'sha256': hashes[path]},
    ],
    if (installed != null) ...{
      'apkBytes': installed.size,
      'apkAbis': installed.abis,
      'bytesPerPart': {
        ...installed.parts,
        // Incremental debug builds can leave large gaps in the file.
        'headers and gaps': installed.parts.values.fold(
          installed.size,
          (left, part) => left - part,
        ),
      },
      'largestFiles': {for (final e in installed.largest) e.name: e.compressed},
      'signingCertificatesSha256': installed.signers,
    },
    'localBuild': local == null
        ? 'none found on this computer'
        : {
            'matchesInstalled': matches,
            'sha256': local.sha256,
            'apkBytes': local.size,
            'built': localBuild!.lastModifiedSync().toIso8601String(),
            if (installed != null)
              'sameSigner':
                  installed.signers.isNotEmpty &&
                  installed.signers.toSet().containsAll(local.signers),
          },
  };
}
