import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mobile_app/models/esp_payload.dart';
import 'package:mobile_app/services/ble_service.dart';
import 'package:mobile_app/services/esp_stream_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Màn 3 320x216 JPEG compression bounds', () {
    Uint8List buildDense320x216Rgba() {
      final canvas = img.Image(width: 320, height: 216, numChannels: 4);
      final rng = math.Random(42);
      for (int y = 0; y < 216; y++) {
        for (int x = 0; x < 320; x++) {
          final isRoad = (x % 44 < 6) || (y % 36 < 5);
          final isBuilding = !isRoad && ((x ~/ 18 + y ~/ 14) % 3 == 0);
          final noise = rng.nextInt(32);
          final r = isRoad ? 245 : (isBuilding ? 150 + noise : 205 + noise);
          final g = isRoad ? 248 : (isBuilding ? 160 + noise : 215 + noise);
          final b = isRoad ? 250 : (isBuilding ? 175 + noise : 200 + noise);
          canvas.setPixelRgba(x, y, r.clamp(0, 255), g.clamp(0, 255), b.clamp(0, 255), 255);
        }
      }
      img.drawLine(
        canvas,
        x1: 20,
        y1: 200,
        x2: 240,
        y2: 30,
        color: img.ColorRgba8(0, 102, 255, 255),
        thickness: 8,
      );
      return Uint8List.fromList(canvas.getBytes(order: img.ChannelOrder.rgba));
    }

    test('keeps complex 320x216 Màn 3 frame within <= 15500 B for low-latency Wi-Fi TCP', () async {
      final ble = BleService();
      final stream = EspStreamService(bleService: ble);
      expect(stream.debugMaxJpegFrameBytes, lessThanOrEqualTo(15500));
      final rgba = buildDense320x216Rgba();

      final jpg = await stream.debugCompressRgbaToJpeg(rgba, 320, 216, quality: 70);
      expect(jpg, isNotNull);
      expect(jpg!.length, greaterThan(0));
      expect(jpg.length, lessThanOrEqualTo(15500));
      expect(jpg.length, lessThanOrEqualTo(32700));
      expect(jpg[0], 0xFF);
      expect(jpg[1], 0xD8);

      final decoded = img.decodeJpg(jpg)!;
      expect(decoded.width, 320);
      expect(decoded.height, 216);

      stream.dispose();
      ble.dispose();
    });

    test('keeps 320x216 Màn 3 frame within <= 6800 B (MTU 185) and <= 9500 B (MTU 512) for smooth BLE', () async {
      final ble = BleService();
      final stream = EspStreamService(bleService: ble);
      final rgba = buildDense320x216Rgba();

      final jpg512 = await stream.debugCompressRgbaToJpeg(
        rgba,
        320,
        216,
        quality: 48,
        maxBytesOverride: BleService.computeBleMaxJpegBytes(mtu: 512, isNav: true),
      );
      expect(jpg512, isNotNull);
      expect(jpg512!.length, greaterThan(0));
      expect(jpg512.length, lessThanOrEqualTo(9500));

      final jpg185 = await stream.debugCompressRgbaToJpeg(
        rgba,
        320,
        216,
        quality: 48,
        maxBytesOverride: BleService.computeBleMaxJpegBytes(mtu: 185, isNav: true),
      );
      expect(jpg185, isNotNull);
      expect(jpg185!.length, greaterThan(0));
      expect(jpg185.length, lessThanOrEqualTo(6800));
      expect(jpg185[0], 0xFF);
      expect(jpg185[1], 0xD8);

      stream.dispose();
      ble.dispose();
    });
  });

  group('TCP ACK flow control & zombie socket detection', () {
    test('computeRemainingTcpInFlight counts 0x4B ACK bytes and clamps to [0, maxInFlight]', () {
      expect(
        EspStreamService.computeRemainingTcpInFlight(
          currentInFlight: 2,
          rxChunk: const [0x4B],
        ),
        1,
      );
      expect(
        EspStreamService.computeRemainingTcpInFlight(
          currentInFlight: 2,
          rxChunk: const [0x4B, 0x4B, 0x4B],
        ),
        0,
      );
      expect(
        EspStreamService.computeRemainingTcpInFlight(
          currentInFlight: 1,
          rxChunk: const [0x41, 0x42],
        ),
        1,
      );
    });

    test('canSendNextTcpFrame bounds pipeline and recovers cleanly after stale ACK timeout', () {
      expect(
        EspStreamService.canSendNextTcpFrame(
          inFlight: 0,
          elapsedSinceLastSendMs: 20,
          staleAckTimeoutMs: 650,
        ),
        isTrue,
      );
      expect(
        EspStreamService.canSendNextTcpFrame(
          inFlight: 2,
          elapsedSinceLastSendMs: 400,
          staleAckTimeoutMs: 650,
        ),
        isFalse,
      );
      expect(
        EspStreamService.canSendNextTcpFrame(
          inFlight: 2,
          elapsedSinceLastSendMs: 650,
          staleAckTimeoutMs: 650,
        ),
        isTrue,
      );
    });

    test('isTcpAckTimedOut triggers reconnect at >= 3800 ms without ACK', () {
      final t0 = DateTime(2026, 12, 7, 12, 0, 0);
      expect(
        EspStreamService.isTcpAckTimedOut(
          awaitingAckSince: null,
          now: t0.add(const Duration(seconds: 10)),
        ),
        isFalse,
      );
      expect(
        EspStreamService.isTcpAckTimedOut(
          awaitingAckSince: t0,
          now: t0.add(const Duration(milliseconds: 3799)),
        ),
        isFalse,
      );
      expect(
        EspStreamService.isTcpAckTimedOut(
          awaitingAckSince: t0,
          now: t0.add(const Duration(milliseconds: 3800)),
        ),
        isTrue,
      );
    });

    test('normalizeIpAddress strips IPv4-mapped IPv6 prefix cleanly', () {
      expect(EspStreamService.normalizeIpAddress('::ffff:172.20.10.4'), '172.20.10.4');
      expect(EspStreamService.normalizeIpAddress(' 192.168.4.1 '), '192.168.4.1');
      expect(EspStreamService.normalizeIpAddress('  '), isNull);
    });
  });

  group('BLE chunked JPEG protocol & Force BLE toggle', () {
    test('buildBleJpegPackets splits JPEG with 0xAA 0xBB headers and reassembles byte-for-byte', () {
      final fakeJpeg = Uint8List.fromList([
        0xFF,
        0xD8,
        ...List<int>.generate(1024, (i) => (i * 17 + 3) & 0xFF),
        0xFF,
        0xD9,
      ]);
      const frameId = 0x2A;
      const chunkPayload = 175;

      final packets = BleService.buildBleJpegPackets(
        fakeJpeg,
        frameId: frameId,
        maxPayloadPerChunk: chunkPayload,
      );
      final expectedChunks = (fakeJpeg.length / chunkPayload).ceil();
      expect(packets.length, expectedChunks);

      final reassembled = BytesBuilder(copy: false);
      for (var i = 0; i < packets.length; i++) {
        final pkt = packets[i];
        expect(pkt[0], 0xAA);
        expect(pkt[1], 0xBB);
        expect(pkt[2], frameId);
        expect(pkt[3], expectedChunks);
        expect(pkt[4], i);
        reassembled.add(pkt.sublist(5));
      }
      expect(reassembled.toBytes(), equals(fakeJpeg));
    });

    test('buildBleJpegPackets rejects empty, oversized >32700 B, or >255 chunk payloads', () {
      expect(
        BleService.buildBleJpegPackets(
          Uint8List(0),
          frameId: 1,
          maxPayloadPerChunk: 175,
        ),
        isEmpty,
      );
      expect(
        BleService.buildBleJpegPackets(
          Uint8List(32701),
          frameId: 1,
          maxPayloadPerChunk: 175,
        ),
        isEmpty,
      );
      expect(
        BleService.buildBleJpegPackets(
          Uint8List(6000),
          frameId: 1,
          maxPayloadPerChunk: 20, // 300 chunks > 255
        ),
        isEmpty,
      );
    });

    test('computeBleChunkPayloadSize & computeBleMaxJpegBytes scale with negotiated MTU', () {
      expect(BleService.computeBleChunkPayloadSize(512), 495);
      expect(BleService.computeBleChunkPayloadSize(185), 177);
      expect(BleService.computeBleChunkPayloadSize(23), 177);
      expect(BleService.computeBleMaxJpegBytes(mtu: 512, isNav: true), 9500);
      expect(BleService.computeBleMaxJpegBytes(mtu: 185, isNav: true), 6800);
      expect(BleService.computeBleMaxJpegBytes(mtu: 512, isNav: false), 6000);
    });

    test('selectMapStreamRoute prioritizes Wi-Fi and falls back / assists via BLE cleanly', () {
      // 1. Healthy Wi-Fi always wins even when BLE map toggle is ON
      expect(
        EspStreamService.selectMapStreamRoute(
          bleConnected: true,
          wifiSocketOpen: true,
          wifiStalled: false,
          isNav: true,
          bleMapStreamEnabled: true,
        ),
        MapStreamRoute.wifi,
      );

      // 2. Wi-Fi stalled 1-2s -> BLE assist on Màn 3 when toggle is ON
      expect(
        EspStreamService.selectMapStreamRoute(
          bleConnected: true,
          wifiSocketOpen: true,
          wifiStalled: true,
          isNav: true,
          bleMapStreamEnabled: true,
        ),
        MapStreamRoute.bleWifiStallAssist,
      );

      // 3. Wi-Fi stalled 1-2s on Màn 3 when toggle is OFF -> stay on Wi-Fi/Màn 2 fallback
      expect(
        EspStreamService.selectMapStreamRoute(
          bleConnected: true,
          wifiSocketOpen: true,
          wifiStalled: true,
          isNav: true,
          bleMapStreamEnabled: false,
        ),
        MapStreamRoute.wifi,
      );

      // 4. No Wi-Fi on Màn 3 with toggle ON -> stream Màn 3 map via BLE
      expect(
        EspStreamService.selectMapStreamRoute(
          bleConnected: true,
          wifiSocketOpen: false,
          wifiStalled: false,
          isNav: true,
          bleMapStreamEnabled: true,
        ),
        MapStreamRoute.bleFallback,
      );

      // 5. No Wi-Fi on Màn 3 with toggle OFF -> none (stays Màn 2 navigation UI)
      expect(
        EspStreamService.selectMapStreamRoute(
          bleConnected: true,
          wifiSocketOpen: false,
          wifiStalled: false,
          isNav: true,
          bleMapStreamEnabled: false,
        ),
        MapStreamRoute.none,
      );

      // 6. No Wi-Fi on Màn 2 -> still allows compact minimap over BLE
      expect(
        EspStreamService.selectMapStreamRoute(
          bleConnected: true,
          wifiSocketOpen: false,
          wifiStalled: false,
          isNav: false,
          bleMapStreamEnabled: false,
        ),
        MapStreamRoute.bleFallback,
      );
    });

    test('setForceBleMapStream toggles state and persists preference', () async {
      final ble = BleService();
      expect(ble.forceBleMapStream, isFalse);

      await ble.setForceBleMapStream(true);
      expect(ble.forceBleMapStream, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('esp_force_ble_map_stream'), isTrue);

      await ble.setForceBleMapStream(false);
      expect(ble.forceBleMapStream, isFalse);
      expect(prefs.getBool('esp_force_ble_map_stream'), isFalse);

      ble.dispose();
    });

    test('detects half-res BLE scale capability from DEVICE_CONFIG ble_scale or fw_ver >= 2.0.3', () {
      expect(BleService.isVersionAtLeast('2.0.3', 2, 0, 3), isTrue);
      expect(BleService.isVersionAtLeast('v2.1.0', 2, 0, 3), isTrue);
      expect(BleService.isVersionAtLeast('2.0.2', 2, 0, 3), isFalse);

      final ble = BleService();
      expect(ble.espSupportsBleScale, isFalse);

      ble.handleIncomingBleMessageForTest(jsonEncode({
        'type': 'DEVICE_CONFIG',
        'fw_ver': '2.0.2',
        'ota': 1,
      }));
      expect(ble.espSupportsBleScale, isFalse);

      ble.handleIncomingBleMessageForTest(jsonEncode({
        'type': 'DEVICE_CONFIG',
        'fw_ver': '2.0.3',
        'ota': 1,
        'ble_scale': 1,
      }));
      expect(ble.espSupportsBleScale, isTrue);

      ble.handleIncomingBleMessageForTest(jsonEncode({
        'type': 'DEVICE_CONFIG',
        'fw_ver': '2.0.4',
        'ota': 1,
      }));
      expect(ble.espSupportsBleScale, isTrue);
      ble.dispose();
    });

    test('compresses half-res BLE frames (160x108 & 72x112) within high-FPS budgets', () async {
      final ble = BleService();
      final stream = EspStreamService(bleService: ble);

      expect(
        EspStreamService.selectBleOutputSize(isNav: true, espSupportsBleScale: true),
        (width: 160, height: 108),
      );
      expect(
        EspStreamService.selectBleOutputSize(isNav: false, espSupportsBleScale: true),
        (width: 72, height: 112),
      );

      final navImg = img.Image(width: 320, height: 216, numChannels: 4);
      final rng = math.Random(99);
      for (int y = 0; y < 216; y++) {
        for (int x = 0; x < 320; x++) {
          final n = rng.nextInt(36);
          navImg.setPixelRgba(x, y, 160 + n, 175 + n, 195 + n, 255);
        }
      }
      final navRgba = Uint8List.fromList(navImg.getBytes(order: img.ChannelOrder.rgba));
      final jpgNav = await stream.debugCompressRgbaToJpeg(
        navRgba,
        320,
        216,
        quality: 30,
        outputWidth: 160,
        outputHeight: 108,
        maxBytesOverride: BleService.computeBleMaxJpegBytes(
          mtu: 185,
          isNav: true,
          halfRes: true,
        ),
      );
      expect(jpgNav, isNotNull);
      expect(jpgNav!.length, lessThanOrEqualTo(1850));
      final decodedNav = img.decodeJpg(jpgNav)!;
      expect(decodedNav.width, 160);
      expect(decodedNav.height, 108);

      final standbyImg = img.Image(width: 144, height: 224, numChannels: 4);
      for (int y = 0; y < 224; y++) {
        for (int x = 0; x < 144; x++) {
          final n = rng.nextInt(30);
          standbyImg.setPixelRgba(x, y, 180 + n, 190 + n, 200 + n, 255);
        }
      }
      final standbyRgba = Uint8List.fromList(standbyImg.getBytes(order: img.ChannelOrder.rgba));
      final jpgStandby = await stream.debugCompressRgbaToJpeg(
        standbyRgba,
        144,
        224,
        quality: 38,
        outputWidth: 72,
        outputHeight: 112,
        maxBytesOverride: BleService.computeBleMaxJpegBytes(
          mtu: 185,
          isNav: false,
          halfRes: true,
        ),
      );
      expect(jpgStandby, isNotNull);
      expect(jpgStandby!.length, lessThanOrEqualTo(1350));
      final decodedStandby = img.decodeJpg(jpgStandby)!;
      expect(decodedStandby.width, 72);
      expect(decodedStandby.height, 112);

      stream.dispose();
      ble.dispose();
    });

    test('uses Write-With-Response on final chunk only when write is supported to prevent BLE queue lag', () {
      expect(
        BleService.shouldUseWriteWithoutResponseForChunk(
          chunkIndex: 0,
          totalChunks: 4,
          supportsWrite: true,
          supportsWriteWithoutResponse: true,
        ),
        isTrue,
      );
      expect(
        BleService.shouldUseWriteWithoutResponseForChunk(
          chunkIndex: 3,
          totalChunks: 4,
          supportsWrite: true,
          supportsWriteWithoutResponse: true,
        ),
        isFalse,
      );
      expect(
        BleService.shouldUseWriteWithoutResponseForChunk(
          chunkIndex: 0,
          totalChunks: 1,
          supportsWrite: false,
          supportsWriteWithoutResponse: true,
        ),
        isTrue,
      );
      expect(
        BleService.computeBleMaxJpegBytes(mtu: 512, isNav: true, halfRes: true),
        2400,
      );
      expect(
        BleService.computeBleMaxJpegBytes(mtu: 185, isNav: false, halfRes: true),
        1350,
      );
    });
  });

  group('EspNavPayload battery NVS spam guard', () {
    test('omits bat when includeBattery is false while preserving bat <= 180B by default', () {
      final payload = EspNavPayload(
        turnCode: 2,
        distanceToTurn: 120,
        totalDistance: 2400,
        etaMinutes: 7,
        streetName: 'Phố Nguyễn Văn Cừ',
        currentSpeed: 38,
        stepIndex: 1,
        totalSteps: 5,
        currentClock: '14:05',
        batteryLevel: 87,
        isNavigating: true,
      );

      final withBatStr = payload.toJsonString();
      final withBat = jsonDecode(withBatStr) as Map<String, dynamic>;
      expect(withBat['bat'], 87);
      expect(utf8.encode(withBatStr).length, lessThanOrEqualTo(180));

      final withoutBatStr = payload.toJsonString(includeBattery: false);
      final withoutBat = jsonDecode(withoutBatStr) as Map<String, dynamic>;
      expect(withoutBat.containsKey('bat'), isFalse);
      expect(withoutBat['nav'], 1);
      expect(withoutBat['turn'], 2);
      expect(utf8.encode(withoutBatStr).length, lessThanOrEqualTo(180));
    });
  });
}
