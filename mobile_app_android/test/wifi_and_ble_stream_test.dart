import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mobile_app/services/ble_service.dart';
import 'package:mobile_app/services/esp_stream_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Half-res high-FPS BLE streaming', () {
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

    test('uses Write-With-Response on final chunk & caps Wi-Fi TCP frames <= 15500 B', () async {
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

      final ble = BleService();
      final stream = EspStreamService(bleService: ble);
      expect(stream.debugMaxJpegFrameBytes, lessThanOrEqualTo(15500));
      final navImg = img.Image(width: 320, height: 216, numChannels: 4);
      final rng = math.Random(42);
      for (int y = 0; y < 216; y++) {
        for (int x = 0; x < 320; x++) {
          final n = rng.nextInt(32);
          navImg.setPixelRgba(x, y, 160 + n, 175 + n, 195 + n, 255);
        }
      }
      final navRgba = Uint8List.fromList(navImg.getBytes(order: img.ChannelOrder.rgba));
      final wifiJpg = await stream.debugCompressRgbaToJpeg(navRgba, 320, 216, quality: 70);
      expect(wifiJpg, isNotNull);
      expect(wifiJpg!.length, lessThanOrEqualTo(15500));

      stream.dispose();
      ble.dispose();
    });
  });
}
