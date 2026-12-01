import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/user_profile.dart';
import '../models/call_sync_item.dart';
import '../models/lead_item.dart';

/// Privacy-First Local Encrypted Storage Service
/// Uses Android KeyStore (hardware-backed AES-256) to ensure credentials
/// never leak to third-party applications.
class StorageService {
  static final StorageService _instance = StorageService._internal();
  factory StorageService() => _instance;
  StorageService._internal();

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  String? _cachedToken;
  String? _cachedRefreshToken;
  UserProfile? _cachedUser;

  static const String _keyToken = 'auth_token';
  static const String _keyRefreshToken = 'auth_refresh_token';
  static const String _keyUser = 'user_profile';
  static const String _keyBaseUrl = 'crm_base_url';
  static const String _keyCallQueue = 'offline_call_queue';
  static const String _defaultUrl = 'https://crm.textorasms.com';

  static bool isAllowedBaseUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    if (uri.scheme == 'https') return true;
    if (uri.scheme == 'http') {
      final host = uri.host.toLowerCase();
      return host == 'localhost' || host == '127.0.0.1' || host == '10.0.2.2';
    }
    return false;
  }

  Future<void> saveToken(String token) async {
    _cachedToken = token;
    try {
      await _secureStorage.write(key: _keyToken, value: token);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyToken);
    } catch (_) {}
  }

  Future<String?> getToken() async {
    if (_cachedToken != null && _cachedToken!.isNotEmpty) {
      return _cachedToken;
    }
    try {
      final sec = await _secureStorage.read(key: _keyToken);
      if (sec != null && sec.isNotEmpty) {
        _cachedToken = sec;
        return sec;
      }
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      final prefVal = prefs.getString(_keyToken);
      if (prefVal != null && prefVal.isNotEmpty) {
        _cachedToken = prefVal;
        try {
          await _secureStorage.write(key: _keyToken, value: prefVal);
          await prefs.remove(_keyToken);
        } catch (_) {}
        return prefVal;
      }
    } catch (_) {}
    return null;
  }

  Future<void> saveRefreshToken(String token) async {
    _cachedRefreshToken = token;
    try {
      await _secureStorage.write(key: _keyRefreshToken, value: token);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyRefreshToken);
    } catch (_) {}
  }

  Future<String?> getRefreshToken() async {
    if (_cachedRefreshToken != null && _cachedRefreshToken!.isNotEmpty) {
      return _cachedRefreshToken;
    }
    try {
      final sec = await _secureStorage.read(key: _keyRefreshToken);
      if (sec != null && sec.isNotEmpty) {
        _cachedRefreshToken = sec;
        return sec;
      }
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      final prefVal = prefs.getString(_keyRefreshToken);
      if (prefVal != null && prefVal.isNotEmpty) {
        _cachedRefreshToken = prefVal;
        try {
          await _secureStorage.write(key: _keyRefreshToken, value: prefVal);
          await prefs.remove(_keyRefreshToken);
        } catch (_) {}
        return prefVal;
      }
    } catch (_) {}
    return null;
  }

  Future<void> saveUserProfile(UserProfile user) async {
    _cachedUser = user;
    final raw = jsonEncode(user.toJson());
    try {
      await _secureStorage.write(key: _keyUser, value: raw);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyUser);
    } catch (_) {}
  }

  Future<UserProfile?> getUserProfile() async {
    if (_cachedUser != null) return _cachedUser;
    String? raw;
    try {
      raw = await _secureStorage.read(key: _keyUser);
    } catch (_) {}
    if (raw == null || raw.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        raw = prefs.getString(_keyUser);
        if (raw != null && raw.isNotEmpty) {
          try {
            await _secureStorage.write(key: _keyUser, value: raw);
            await prefs.remove(_keyUser);
          } catch (_) {}
        }
      } catch (_) {}
    }
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw);
      _cachedUser = UserProfile.fromJson(map);
      return _cachedUser;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveBaseUrl(String url) async {
    final trimmed = url.trim().replaceAll(RegExp(r'/+$'), '');
    if (!isAllowedBaseUrl(trimmed)) {
      throw ArgumentError('Server URL must use HTTPS (or localhost for local development).');
    }
    try {
      await _secureStorage.write(key: _keyBaseUrl, value: trimmed);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyBaseUrl, trimmed);
    } catch (_) {}
  }

  Future<String> getBaseUrl() async {
    String? url;
    try {
      url = await _secureStorage.read(key: _keyBaseUrl);
    } catch (_) {}
    if (url == null || url.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        url = prefs.getString(_keyBaseUrl);
      } catch (_) {}
    }
    if (url == null ||
        url.contains('192.168.') ||
        url.contains('workers.dev') ||
        !isAllowedBaseUrl(url)) {
      return _defaultUrl;
    }
    return url;
  }

  Future<void> clearAuth() async {
    _cachedToken = null;
    _cachedRefreshToken = null;
    _cachedUser = null;
    try {
      await _secureStorage.delete(key: _keyToken);
      await _secureStorage.delete(key: _keyRefreshToken);
      await _secureStorage.delete(key: _keyUser);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyToken);
      await prefs.remove(_keyRefreshToken);
      await prefs.remove(_keyUser);
      await prefs.remove(_keyCallQueue);
      await prefs.remove(_keyProcessedInboundCalls);
    } catch (_) {}
  }

  // --- Offline Call Queue & History ---

  Future<List<CallSyncItem>> getCallHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(_keyCallQueue) ?? [];
    return rawList.map((str) {
      try {
        return CallSyncItem.fromJson(jsonDecode(str));
      } catch (_) {
        return null;
      }
    }).whereType<CallSyncItem>().toList();
  }

  Future<void> saveCallRecord(CallSyncItem item) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await getCallHistory();
    // Add to top of list
    current.insert(0, item);
    // Keep last 200 logs
    final trimmed = current.take(200).toList();
    final encoded = trimmed.map((e) => jsonEncode(e.toJson())).toList();
    await prefs.setStringList(_keyCallQueue, encoded);
  }

  static const String _keyProcessedInboundCalls = 'processed_inbound_calls';

  Future<bool> isCallSignatureProcessed(String signature) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_keyProcessedInboundCalls) ?? [];
    return list.contains(signature);
  }

  Future<void> markCallSignatureProcessed(String signature) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_keyProcessedInboundCalls) ?? [];
    if (!list.contains(signature)) {
      list.insert(0, signature);
      await prefs.setStringList(_keyProcessedInboundCalls, list.take(300).toList());
    }
  }

  Future<void> updateCallRecordSyncStatus(String id, bool isSynced) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await getCallHistory();
    for (var item in current) {
      if (item.id == id) {
        item.isSynced = isSynced;
      }
    }
    final encoded = current.map((e) => jsonEncode(e.toJson())).toList();
    await prefs.setStringList(_keyCallQueue, encoded);
  }

  Future<void> finalizeLocalCallRecord({
    required String callId,
    required String phoneNumber,
    required String disposition,
    required int durationSeconds,
    String? remark,
    bool isInterested = false,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await getCallHistory();
    final cleanDigits = phoneNumber.replaceAll(RegExp(r'\D'), '');
    final suffix = cleanDigits.length >= 10 ? cleanDigits.substring(cleanDigits.length - 10) : cleanDigits;

    // Update or remove temporary 'Captured from SIM dialer' placeholder so server record never duplicates
    final nextList = <CallSyncItem>[];
    bool replaced = false;
    for (final item in current) {
      final itemDigits = item.phoneNumber.replaceAll(RegExp(r'\D'), '');
      final itemSuffix = itemDigits.length >= 10 ? itemDigits.substring(itemDigits.length - 10) : itemDigits;
      final isPlaceholder = item.id == callId ||
          (item.remark == 'Captured from SIM dialer' && itemSuffix == suffix && (item.durationSeconds - durationSeconds).abs() <= 3);
      if (isPlaceholder && !replaced) {
        replaced = true;
        nextList.add(CallSyncItem(
          id: item.id,
          leadId: item.leadId,
          phoneNumber: item.phoneNumber,
          durationSeconds: durationSeconds > item.durationSeconds ? durationSeconds : item.durationSeconds,
          disposition: disposition,
          callTimestamp: item.callTimestamp,
          remark: (remark != null && remark.trim().isNotEmpty) ? remark.trim() : item.remark,
          recordingUrl: item.recordingUrl,
          logSource: 'apk_manual',
          leadContactName: item.leadContactName,
          leadCompanyName: item.leadCompanyName,
          leadStatus: item.leadStatus,
          isInterested: isInterested,
          isSynced: true,
        ));
      } else if (!isPlaceholder) {
        nextList.add(item);
      }
    }
    final encoded = nextList.map((e) => jsonEncode(e.toJson())).toList();
    await prefs.setStringList(_keyCallQueue, encoded);
  }

  static const String _keySkippedCallsQueue = 'skipped_calls_queue';

  Future<List<Map<String, dynamic>>> getSkippedCalls() async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(_keySkippedCallsQueue) ?? [];
    final results = <Map<String, dynamic>>[];
    for (final raw in rawList) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        final leadJson = decoded['lead'] as Map<String, dynamic>?;
        final callJson = decoded['call'] as Map<String, dynamic>?;
        final signature = decoded['signature']?.toString() ?? '';
        if (leadJson == null || callJson == null || signature.isEmpty) continue;
        results.add({
          'signature': signature,
          'isInbound': decoded['isInbound'] == true,
          'skippedAt': decoded['skippedAt']?.toString() ?? '',
          'lead': LeadItem.fromJson(leadJson),
          'call': CallSyncItem.fromJson(callJson),
        });
      } catch (_) {}
    }
    return results;
  }

  Future<void> addSkippedCall({
    required String signature,
    required LeadItem lead,
    required CallSyncItem call,
    required bool isInbound,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(_keySkippedCallsQueue) ?? [];
    final filtered = <String>[];
    for (final raw in rawList) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        if (decoded['signature']?.toString() == signature) continue;
        filtered.add(raw);
      } catch (_) {}
    }
    filtered.insert(
      0,
      jsonEncode({
        'signature': signature,
        'isInbound': isInbound,
        'skippedAt': DateTime.now().toIso8601String(),
        'lead': lead.toJson(),
        'call': call.toJson(),
      }),
    );
    await prefs.setStringList(_keySkippedCallsQueue, filtered.take(100).toList());
  }

  Future<void> removeSkippedCall(String signature) async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(_keySkippedCallsQueue) ?? [];
    final filtered = <String>[];
    for (final raw in rawList) {
      try {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        if (decoded['signature']?.toString() == signature) continue;
        filtered.add(raw);
      } catch (_) {}
    }
    await prefs.setStringList(_keySkippedCallsQueue, filtered);
  }
}
