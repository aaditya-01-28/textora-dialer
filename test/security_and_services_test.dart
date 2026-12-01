import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:textora_dialer/models/call_sync_item.dart';
import 'package:textora_dialer/models/user_profile.dart';
import 'package:textora_dialer/services/api_service.dart';
import 'package:textora_dialer/services/storage_service.dart';
import 'package:textora_dialer/services/telephony_service.dart';
import 'package:textora_dialer/services/update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel secureStorageChannel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final Map<String, String> secureStore = {};

  setUp(() async {
    secureStore.clear();
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (MethodCall call) async {
      final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
      final key = args['key']?.toString();
      switch (call.method) {
        case 'write':
          if (key != null && args['value'] != null) {
            secureStore[key] = args['value'].toString();
          }
          return null;
        case 'read':
          return key != null ? secureStore[key] : null;
        case 'delete':
          if (key != null) secureStore.remove(key);
          return null;
        case 'deleteAll':
          secureStore.clear();
          return null;
        default:
          return null;
      }
    });
    await StorageService().clearAuth();
  });

  group('StorageService Security', () {
    test('enforces HTTPS on non-localhost server URLs', () async {
      expect(StorageService.isAllowedBaseUrl('https://crm.textorasms.com'), isTrue);
      expect(StorageService.isAllowedBaseUrl('http://localhost:3000'), isTrue);
      expect(StorageService.isAllowedBaseUrl('http://127.0.0.1:3000'), isTrue);
      expect(StorageService.isAllowedBaseUrl('http://evil.example.com'), isFalse);
      expect(StorageService.isAllowedBaseUrl('javascript:alert(1)'), isFalse);

      await expectLater(
        StorageService().saveBaseUrl('http://insecure.example.com'),
        throwsArgumentError,
      );
    });

    test('stores tokens only in secure storage and wipes queue on clearAuth', () async {
      final storage = StorageService();
      await storage.saveToken('jwt-access-1');
      await storage.saveRefreshToken('jwt-refresh-1');
      await storage.saveUserProfile(UserProfile(
        id: 'u1',
        email: 'rep@example.com',
        fullName: 'Rep One',
        role: 'sales_rep',
        tenantName: 'Tenant A',
      ));
      await storage.saveCallRecord(CallSyncItem(
        id: 'c1',
        phoneNumber: '9876543210',
        durationSeconds: 30,
        disposition: 'Connected',
        callTimestamp: '2026-11-28T06:00:00Z',
      ));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('auth_token'), isNull);
      expect(prefs.getString('auth_refresh_token'), isNull);
      expect(prefs.getString('user_profile'), isNull);
      expect(secureStore['auth_token'], equals('jwt-access-1'));

      await storage.clearAuth();
      expect(await storage.getToken(), isNull);
      expect(await storage.getRefreshToken(), isNull);
      expect(await storage.getCallHistory(), isEmpty);
    });
  });

  group('ApiService Auth Refresh & Offline Queue', () {
    test('uses single-flight token refresh across concurrent 401 calls including push-to-dial', () async {
      final storage = StorageService();
      await storage.saveToken('expired-token');
      await storage.saveRefreshToken('valid-refresh');

      int refreshCalls = 0;
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/auth/refresh') {
          refreshCalls++;
          await Future.delayed(const Duration(milliseconds: 20));
          return http.Response(
            jsonEncode({'accessToken': 'fresh-token', 'refreshToken': 'fresh-refresh'}),
            200,
          );
        }
        final auth = request.headers['Authorization'];
        if (auth != 'Bearer fresh-token') {
          return http.Response(jsonEncode({'error': 'Unauthorized'}), 401);
        }
        if (request.url.path == '/api/telephony/push-to-dial') {
          return http.Response(jsonEncode({'hasJob': false}), 200);
        }
        if (request.url.path == '/api/leads') {
          return http.Response(jsonEncode({'leads': []}), 200);
        }
        return http.Response('{}', 200);
      });

      final api = ApiService.forTest(client: mockClient, storage: storage);
      final results = await Future.wait([
        api.checkPushToDialJob(),
        api.getLeads(),
      ]);

      expect(refreshCalls, equals(1));
      expect(results[0], isNull);
      expect(results[1], isEmpty);
      expect(await storage.getToken(), equals('fresh-token'));
    });

    test('triggers onSessionExpired when refresh fails on 401', () async {
      final storage = StorageService();
      await storage.saveToken('bad-token');
      await storage.saveRefreshToken('bad-refresh');

      bool expiredCalled = false;
      final mockClient = MockClient((request) async {
        return http.Response(jsonEncode({'error': 'Unauthorized'}), 401);
      });

      final api = ApiService.forTest(client: mockClient, storage: storage);
      api.onSessionExpired = () {
        expiredCalled = true;
      };

      await api.updatePushToDialStatus('job-1', 'ringing');
      expect(expiredCalled, isTrue);
      expect(await storage.getToken(), isNull);
    });

    test('flushes offline disposeLead items preserving isInterested and scheduling metadata', () async {
      final storage = StorageService();
      await storage.saveToken('valid-token');
      await storage.saveCallRecord(CallSyncItem(
        id: 'call-offline-1',
        leadId: 'lead-123',
        phoneNumber: '9876543210',
        durationSeconds: 45,
        disposition: 'Callback',
        callTimestamp: '2026-11-28T06:00:00Z',
        remark: 'Call back at 5 PM',
        isInterested: true,
        needsDisposeSync: true,
        callbackDatetime: '2026-11-28T11:30:00Z',
        isSynced: false,
      ));

      Map<String, dynamic>? capturedBody;
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/leads/lead-123/dispose') {
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(jsonEncode({'success': true}), 200);
        }
        return http.Response('{}', 200);
      });

      final api = ApiService.forTest(client: mockClient, storage: storage);
      final synced = await api.flushOfflineQueue();

      expect(synced, equals(1));
      expect(capturedBody?['isInterested'], isTrue);
      expect(capturedBody?['callbackDatetime'], equals('2026-11-28T11:30:00Z'));
      final updatedHistory = await storage.getCallHistory();
      expect(updatedHistory.first.isSynced, isTrue);
    });
  });

  group('TelephonyService & UpdateService', () {
    test('normalizes phone numbers, strips hardcoded PII defaults, and clears caches', () {
      expect(TelephonyService.last10Digits('+91 98765-43210'), equals('9876543210'));
      final pitch = TelephonyService.buildWAPitch(
        contactName: 'Rahul',
        companyName: 'Acme Logistics',
        customTemplate: 'Hi {{contactName}} from {{companyName}} — {{repName}}',
      );
      expect(pitch, equals('Hi Rahul from Acme Logistics — Sales Team'));
      expect(pitch.contains('aaditya@textorasms.com'), isFalse);
      expect(pitch.contains('9902101007'), isFalse);

      final parsedProfile = UserProfile.fromJson({
        'id': 'u2',
        'fullName': 'Priya',
        'email': 'priya@acme.example',
        'role': 'sales_rep',
        'tenant': {
          'name': 'Acme Logistics',
          'planTier': 'growth',
          'maxUsers': 30,
          'brandPrimaryColor': '#10B981',
          'whatsappPitchTemplate': 'Hello {{contactName}}',
          'catalog': [
            {
              'id': 'cat-1',
              'itemType': 'product',
              'category': 'Software',
              'subcategory': 'CRM',
              'name': 'Engage Pro Annual',
              'defaultPrice': 12000,
              'isActive': true,
            }
          ],
        },
      });
      expect(parsedProfile.tenantName, equals('Acme Logistics'));
      expect(parsedProfile.maxUsers, equals(30));
      expect(parsedProfile.whatsappPitchTemplate, equals('Hello {{contactName}}'));
      expect(parsedProfile.catalog.length, equals(1));
      expect(parsedProfile.catalog.first.groupLabel, equals('Product • Software › CRM'));
      expect(parsedProfile.catalog.first.name, equals('Engage Pro Annual'));

      final tel = TelephonyService();
      tel.activeDialedNumber = '9876543210';
      tel.activeLeadId = 'lead-1';
      tel.callInitiatedTime = DateTime.now();
      tel.clearCaches();
      expect(tel.activeDialedNumber, isNull);
      expect(tel.activeLeadId, isNull);
      expect(tel.callInitiatedTime, isNull);
    });

    test('validates trusted HTTPS update URLs and SHA-256 metadata', () {
      expect(
        UpdateService.isTrustedDownloadUrl(
          'https://crm.textorasms.com/downloads/textora-dialer.apk',
          'https://crm.textorasms.com',
        ),
        isTrue,
      );
      expect(
        UpdateService.isTrustedDownloadUrl(
          'http://crm.textorasms.com/downloads/textora-dialer.apk',
          'https://crm.textorasms.com',
        ),
        isFalse,
      );
      expect(
        UpdateService.isTrustedDownloadUrl(
          'https://evil.example/evil.apk',
          'https://crm.textorasms.com',
        ),
        isFalse,
      );

      final info = AppUpdateInfo.fromJson({
        'version': '1.3.11',
        'buildNumber': 25,
        'minSupportedBuild': 20,
        'sha256': 'ABCDEF1234',
      });
      expect(info.minSupportedBuild, equals(20));
      expect(info.expectedSha256, equals('abcdef1234'));
    });
  });
}
