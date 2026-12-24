/// Low-level Dart wrapper around the `BydNativePlugin` Kotlin code.
///
/// This file is a 1:1 mirror of the platform channel — no business
/// logic, no caching, no decoding beyond what the channel itself
/// already does. Higher-level features (e.g. `NativeCarDataSource`)
/// build on top of it.
///
/// Two channels:
///   * MethodChannel `bz5_companion/native_car` — request/response
///   * EventChannel  `bz5_companion/native_car/events` — push events
///     from active subscriptions, flowing in a single broadcast
///     [Stream] for the whole process.
///
/// All methods are idempotent and safe to call repeatedly. They
/// return Dart-native types (no opaque handles): `int`, `double`,
/// `String`, `bool`, `List`, `Map`, `Uint8List`.
library;

import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

class NativeCarChannel {
  static const MethodChannel _method =
      MethodChannel('bz5_companion/native_car');
  static const EventChannel _events =
      EventChannel('bz5_companion/native_car/events');

  // We expose a single broadcast Stream so multiple subscribers can
  // share one underlying EventChannel listener.
  static Stream<NativeEvent>? _eventStream;

  /// Singleton for cheap dependency injection in widgets.
  static final instance = NativeCarChannel._();
  NativeCarChannel._();

  /// Cheap probe — true if the BYD framework class (BYDAutoBodyworkDevice)
  /// is loadable on this device. Cached by the platform side.
  Future<bool> isNativeAvailable() async {
    try {
      final r = await _method.invokeMethod<bool>('isNativeAvailable');
      return r ?? false;
    } on PlatformException {
      // We never want this probe to throw to the UI — a false return
      // simply means "fall back to BLE".
      return false;
    }
  }

  /// v0.1.29+128: stable hardware fingerprint (Settings.Secure.ANDROID_ID).
  /// Sent with pair/start so the server can re-attach a reinstalled
  /// device to its existing identity instead of minting a new one.
  /// Null on any failure — pairing must proceed without it.
  Future<String?> hwFingerprint() async {
    try {
      final r = await _method.invokeMethod<String>('hwFingerprint');
      return (r == null || r.isEmpty) ? null : r;
    } catch (_) {
      // notImplemented / platform error → field simply not sent.
      return null;
    }
  }

  /// Returns the VIN, or null if unavailable.
  /// [fresh] forces a CAN-side fetch (slower); default uses the
  /// framework's cached value.
  Future<String?> detectVin({bool fresh = false}) async {
    try {
      return await _method.invokeMethod<String>('detectVin', {'fresh': fresh});
    } on PlatformException catch (e) {
      // Surface as null — the auto-detector UI should treat this as
      // "not on a head unit" rather than "error". Logs go via the
      // platform side.
      return null;
    }
  }

  /// v0.1.29+107: report the active DiLink platform + HAL engine shape.
  /// Returns a map: { active, platformId, displayName, engineKind,
  /// reason, predictedPlatform, predictedEngine, fingerprint, androidSdk,
  /// overrideId }. Empty map on a non-head-unit / failure (caller shows
  /// nothing). Never throws to the UI.
  Future<Map<String, Object?>> halActivePlatform() async {
    try {
      final r = await _method
          .invokeMethod<Map<Object?, Object?>>('halActivePlatform');
      if (r == null) return const {};
      return r.map((k, v) => MapEntry(k.toString(), v));
    } on PlatformException {
      return const {};
    }
  }

  /// v0.1.29+107: override the DiLink platform choice ("BZ3"/"BZ5"), or
  /// pass null to clear and return to auto-detection. Takes effect on the
  /// next halStreamStart.
  Future<void> halSetPlatformOverride(String? id) async {
    try {
      await _method.invokeMethod<bool>('halSetPlatformOverride', {'id': id});
    } on PlatformException {
      // best-effort; ignored on phone / non-HU
    }
  }

  /// Read a one-shot DTC snapshot from the diag socket.
  ///
  /// [command] is one of `latest_diag_data` (active faults) or
  /// `all_diag_data` (active + historic).
  Future<List<Map<String, Object?>>> diagSnapshot({
    String command = 'latest_diag_data',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final raw = await _method.invokeMethod<List<Object?>>('diagSnapshot', {
      'command': command,
      'timeoutMs': timeout.inMilliseconds,
    });
    if (raw == null) return const [];
    // Each entry is a Map<String, Object?>; coerce to that type.
    return raw
        .whereType<Map<Object?, Object?>>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  /// Read a single property by hex name (`"0x99002B0A"`).
  ///
  /// Returns the structured response map produced by
  /// [BydCarPropertyClient.decodeResponse]:
  /// `{name, ok, code?, errorMsg?, value?, type?, featureId?}`.
  Future<Map<String, Object?>> getProperty(String name) async {
    final r = await _method.invokeMethod<Map<Object?, Object?>>(
        'getProperty', {'name': name});
    return (r ?? {}).map((k, v) => MapEntry(k.toString(), v));
  }

  /// Bulk read.
  Future<List<Map<String, Object?>>> getProperties(List<String> names) async {
    final r = await _method.invokeMethod<List<Object?>>(
        'getProperties', {'names': names});
    if (r == null) return const [];
    return r
        .whereType<Map<Object?, Object?>>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  /// Probe the server-side config for one or more property names.
  /// Useful as a runtime calibration tool — for unknown features the
  /// returned `dataType` reveals whether the value will be an int /
  /// long / float / byte array.
  Future<List<Map<String, Object?>>> getPropertyConfig(List<String> names) async {
    final r = await _method.invokeMethod<List<Object?>>(
        'getPropertyConfig', {'names': names});
    if (r == null) return const [];
    return r
        .whereType<Map<Object?, Object?>>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  /// Subscribe to push events on the given property names. Returns
  /// the list of names that were actually subscribed to (the platform
  /// dedupes — repeated calls for the same name don't multiply
  /// listeners).
  ///
  /// Use [events] to receive the actual updates.
  Future<List<String>> subscribe(List<String> names) async {
    final r = await _method.invokeMethod<List<Object?>>('subscribe', {'names': names});
    if (r == null) return const [];
    return r.whereType<String>().toList();
  }

  Future<void> unsubscribe(List<String> names) async {
    await _method.invokeMethod<bool>('unsubscribe', {'names': names});
  }

  /// Write a property. The type hint helps the platform side serialize:
  /// `'int'`, `'long'`, `'float'`, `'double'`, `'bytes'`.
  Future<NativeStatus> setProperty(
    String name,
    Object value, {
    String? type,
  }) async {
    final r = await _method.invokeMethod<Map<Object?, Object?>>(
      'setProperty',
      {'name': name, 'value': value, 'type': type},
    );
    return NativeStatus.fromMap((r ?? const {}).map(
        (k, v) => MapEntry(k.toString(), v)));
  }

  /// Get the OS-side permission state for every BYDAUTO_* permission
  /// the plugin knows about. Useful for a settings/onboarding screen
  /// that walks the user through runtime grants.
  Future<List<PermissionStatus>> checkPermissions() async {
    final r = await _method.invokeMethod<List<Object?>>('checkPermissions');
    if (r == null) return const [];
    return r
        .whereType<Map<Object?, Object?>>()
        .map((m) => PermissionStatus.fromMap(
            m.map((k, v) => MapEntry(k.toString(), v))))
        .toList();
  }

  /// Pull recent log entries from the in-process ring buffer. This is
  /// the no-adb workflow: every BydLogger.{i,w,e} call on the platform
  /// side both writes to logcat AND appends to this ring. The Native
  /// Explorer screen polls this on a timer so the user can see errors
  /// without ever connecting a cable.
  ///
  /// [count] caps the returned list size (max 500).
  /// [sinceTs] is the millisecond timestamp of the newest entry the
  /// caller already has; only strictly newer entries are returned.
  /// Pass null on the first pull, then the `ts` of the last entry on
  /// subsequent pulls for incremental tailing.
  Future<List<NativeLogEntry>> pullLogs({int count = 200, int? sinceTs}) async {
    final raw = await _method.invokeMethod<List<Object?>>('pullLogs', {
      'count': count,
      'sinceTs': sinceTs,
    });
    if (raw == null) return const [];
    return raw
        .whereType<Map<Object?, Object?>>()
        .map((m) => NativeLogEntry.fromMap(
            m.map((k, v) => MapEntry(k.toString(), v))))
        .toList();
  }

  /// Wipe the in-process log ring. Does not affect android.util.Log /
  /// logcat — only the in-app buffer.
  Future<void> clearLogs() async {
    await _method.invokeMethod<bool>('clearLogs');
  }

  /// Launch Android Settings → App info for our package, so the user
  /// can flip dangerous-level BYDAUTO_* permissions manually. Returns
  /// false only if the launcher rejected the intent (very rare).
  ///
  /// This is the no-adb substitute for `adb shell pm grant ...`.
  Future<bool> openAppSettings() async {
    final r = await _method.invokeMethod<bool>('openAppSettings');
    return r ?? false;
  }

  /// v0.1.26+14: programmatically trigger the system runtime-permission
  /// prompt for every dangerous-level BYDAUTO_* permission that the
  /// manifest declares but the OS hasn't granted yet.
  ///
  /// Returns a map: `{ok: bool, requested: int, alreadyGranted: int,
  /// names?: List<String>, error?: String}`.
  ///
  /// This is a different mechanism from openAppSettings: that opens the
  /// system Settings UI; this asks the framework directly via
  /// ActivityCompat.requestPermissions. Some signature-protected
  /// permissions don't appear in Settings as user-flippable entries
  /// but can still be granted (or at least requested) via this API.
  Future<Map<String, Object?>> requestRuntimePermissions() async {
    final r = await _method
        .invokeMethod<Map<Object?, Object?>>('requestRuntimePermissions');
    if (r == null) return const {'ok': false, 'error': 'no_response'};
    return r.map((k, v) => MapEntry(k.toString(), v));
  }

  /// One-shot environment snapshot: carserver presence/version, content
  /// provider resolution, BYD framework class availability, granted
  /// permission count, etc. Used by the "Diagnostics" panel and by the
  /// "Export diagnostics" button.
  Future<Map<String, Object?>> getDiagnostics() async {
    final r = await _method
        .invokeMethod<Map<Object?, Object?>>('getDiagnostics');
    if (r == null) return const {};
    return r.map((k, v) => MapEntry(k.toString(), v));
  }

  /// v0.1.27+1: deep matrix probe of every way we know to reach
  /// ICarPropertyService — different URIs, different AIDL FQCNs,
  /// `ContentProvider.call()` fallback, and `ServiceManager.getService()`.
  /// Used by Native Explorer's "Probe connection paths" button when the
  /// canonical bootstrap returns null (as observed on carserver
  /// 2.1.0-alpha10).
  ///
  /// Returns a structured report. The key field `rendered` is a
  /// pre-formatted human-readable dump suitable for clipboard.
  Future<Map<String, Object?>> probeConnectionPaths() async {
    final r = await _method
        .invokeMethod<Map<Object?, Object?>>('probeConnectionPaths');
    if (r == null) return const {};
    return r.map((k, v) => MapEntry(k.toString(), v));
  }

  /// v0.1.27+1: probe every HAL device class we know about. Independent
  /// of ICarPropertyService — talks to `BYDAutoXxxDevice` factories
  /// through reflection, the same path BydVinDetector uses.
  ///
  /// Returns one map per domain with: name, ordinal, classLoaded,
  /// getInstanceOk, getInstanceErr, hasGenericGet, methodsPublic (up to
  /// 40), commonGranted, getGranted.
  Future<List<Map<String, Object?>>> halProbeAll() async {
    final r = await _method.invokeMethod<List<Object?>>('halProbeAll');
    if (r == null) return const [];
    return r
        .whereType<Map<Object?, Object?>>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  /// v0.1.27+1: call `BYDAutoXxxDevice.get(int[], Class)` directly via
  /// reflection. Bypasses ICarPropertyService entirely.
  ///
  /// [domain] is one of the names in `BydHalProbe.DOMAINS` (e.g.
  /// `'ENERGY'`, `'SPEED'`, `'CHARGING'`). [featureIds] are the integer
  /// IDs from the proto catalog (or hex literals from the recon doc).
  ///
  /// Returns a map describing success or failure. On success: `ok=true`,
  /// `typeHint`, `value`. On failure: `ok=false`, `error`, `errorClass`.
  Future<Map<String, Object?>> halGet(String domain, List<int> featureIds) async {
    final r = await _method.invokeMethod<Map<Object?, Object?>>(
      'halGet',
      {'domain': domain, 'featureIds': featureIds},
    );
    if (r == null) return const {'ok': false, 'error': 'no_response'};
    return r.map((k, v) => MapEntry(k.toString(), v));
  }

  /// v0.2.55+254: код батареи (STATISTIC_BATTERY_SERIAL_NUMBER) одним
  /// чтением: буфер ASCII. null — машина не отдала; причина в журнале.
  Future<String?> readBatteryCode() async {
    final r = await halGet('STATISTIC', const [0x99000191])
        .timeout(const Duration(seconds: 3));
    final v = r['value'];
    if (v is List && v.isNotEmpty) {
      return String.fromCharCodes([
        for (final b in v) b is int && b > 32 && b < 127 ? b : 32
      ]);
    }
    if (v is String && v.trim().isNotEmpty) return v.trim();
    debugPrint('BatteryCode: get gave nothing, ok=${r['ok']} '
        'type=${r['typeHint']} ${r['errorClass'] ?? ''}');
    return null;
  }

  /// v0.1.29+100: read one table of the byd `car_status` ContentProvider.
  /// Returns the native result map (`available`, `kv`, `rows`, `summary`,
  /// …) or null if the channel itself failed. The native side never
  /// throws for a missing/refused provider — it returns `available=false`
  /// — so a null here means the MethodChannel call genuinely broke.
  ///
  /// [table] defaults to `car_status` (key/value health + maintenance).
  /// Pass `dicare_record` for the (currently empty) service-event log.
  Future<Map<String, dynamic>?> queryCarStatus({String table = 'car_status'}) async {
    try {
      final r = await _method.invokeMethod<Map<Object?, Object?>>(
        'queryCarStatus',
        {'table': table},
      );
      if (r == null) return null;
      return r.map((k, v) => MapEntry(k.toString(), v));
    } on PlatformException {
      // Treat a hard channel failure as "no data" — the Status screen
      // shows an honest empty state rather than an error dialog.
      return null;
    }
  }

  /// Broadcast stream of all subscription events. Multiple listeners
  /// share one underlying EventChannel handle.
  Stream<NativeEvent> get events {
    return _eventStream ??= _events
        .receiveBroadcastStream()
        .map((raw) {
          if (raw is Map) {
            return NativeEvent.fromMap(raw.map(
                (k, v) => MapEntry(k.toString(), v)));
          }
          // Some platform implementations may stream non-Map payloads
          // (e.g. raw strings for debug builds). Wrap so the UI never
          // sees an untyped object.
          return NativeEvent.raw(raw);
        })
        .asBroadcastStream();
  }
}

/// A single push event from `registerValueCallback`.
class NativeEvent {
  final String name;
  final Object? value;
  final String? type;
  final int? tsMs;
  final Object? raw; // populated for non-standard payloads only

  const NativeEvent({
    required this.name,
    required this.value,
    required this.type,
    required this.tsMs,
    this.raw,
  });

  factory NativeEvent.fromMap(Map<String, Object?> m) => NativeEvent(
        name: (m['name'] ?? '').toString(),
        value: m['value'],
        type: m['type'] as String?,
        tsMs: (m['tsMs'] as num?)?.toInt(),
      );

  factory NativeEvent.raw(Object? raw) => NativeEvent(
        name: '<raw>',
        value: null,
        type: null,
        tsMs: DateTime.now().millisecondsSinceEpoch,
        raw: raw,
      );

  @override
  String toString() => 'NativeEvent($name=$value [$type])';
}

class NativeStatus {
  final int code;
  final String? description;
  const NativeStatus(this.code, this.description);
  bool get ok => code == 0;
  factory NativeStatus.fromMap(Map<String, Object?> m) => NativeStatus(
        (m['code'] as num?)?.toInt() ?? -1,
        m['description'] as String?,
      );

  @override
  String toString() => ok ? 'NativeStatus.ok' : 'NativeStatus($code, $description)';
}

class PermissionStatus {
  final String permission;
  final String label;
  final bool declared;
  final bool granted;
  final bool dangerous;

  const PermissionStatus({
    required this.permission,
    required this.label,
    required this.declared,
    required this.granted,
    required this.dangerous,
  });

  factory PermissionStatus.fromMap(Map<String, Object?> m) => PermissionStatus(
        permission: (m['permission'] ?? '').toString(),
        label: (m['label'] ?? '').toString(),
        declared: (m['declared'] as bool?) ?? false,
        granted: (m['granted'] as bool?) ?? false,
        dangerous: (m['dangerous'] as bool?) ?? false,
      );
}

/// One log line pulled from the platform-side ring buffer.
///
/// [ts] is the millisecond timestamp at which BydLogger captured the
/// entry on the JVM side. [level] is one of `I`/`W`/`E` (`V` and `D`
/// are intentionally not retained in the ring). [throwable], when
/// non-null, is a 6-frame stack summary.
class NativeLogEntry {
  final int ts;
  final String level;
  final String tag;
  final String message;
  final String? throwable;

  const NativeLogEntry({
    required this.ts,
    required this.level,
    required this.tag,
    required this.message,
    required this.throwable,
  });

  factory NativeLogEntry.fromMap(Map<String, Object?> m) => NativeLogEntry(
        ts: (m['ts'] as num?)?.toInt() ?? 0,
        level: (m['level'] ?? '?').toString(),
        tag: (m['tag'] ?? '').toString(),
        message: (m['message'] ?? '').toString(),
        throwable: m['throwable'] as String?,
      );

  DateTime get dateTime => DateTime.fromMillisecondsSinceEpoch(ts);

  @override
  String toString() {
    final t = DateTime.fromMillisecondsSinceEpoch(ts);
    final h = t.hour.toString().padLeft(2, '0');
    final m = t.minute.toString().padLeft(2, '0');
    final s = t.second.toString().padLeft(2, '0');
    final ms = t.millisecond.toString().padLeft(3, '0');
    return '$h:$m:$s.$ms $level/$tag: $message';
  }
}
