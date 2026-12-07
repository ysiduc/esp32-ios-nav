import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ble_service.dart';
import 'esp_stream_service.dart';
import 'navigation_manager.dart';
import 'phone_media_service.dart';

class AndroidBridgeService extends ChangeNotifier with WidgetsBindingObserver {
  static const MethodChannel _bridgeChannel = MethodChannel('com.ysiduc.esp32nav/android_bridge');
  static const EventChannel _mediaNotifChannel = EventChannel('com.ysiduc.esp32nav/media_notif_stream');

  static const String _prefCropMode = 'android_waze_crop_mode';
  static const String _prefJpegQuality = 'android_waze_jpeg_quality';
  static const String _prefTargetFps = 'android_waze_target_fps';
  static const String _prefTargetPkg = 'android_waze_target_pkg';

  BleService _bleService;
  EspStreamService _espStreamService;
  NavigationManager _navManager;
  PhoneMediaService _mediaService;

  StreamSubscription<dynamic>? _eventSub;
  Timer? _navKeepaliveTimer;

  bool _isStreaming = false;
  bool _isStarting = false;
  bool _wsConnected = false;
  double _liveFps = 0.0;
  int _liveFrameKb = 0;
  String _wsUrl = 'ws://192.168.4.1:8080';
  String? _lastError;

  String _cropMode = 'auto'; // 'auto', 'portrait', 'landscape'
  int _jpegQuality = 68; // 50..85
  int _targetFps = 11; // 8..15
  String _targetPackage = 'com.waze';
  bool _notificationAccessGranted = false;

  String _lastSmsSig = '';
  DateTime _lastSmsAt = DateTime.fromMillisecondsSinceEpoch(0);

  AndroidBridgeService({
    required BleService bleService,
    required EspStreamService espStreamService,
    required NavigationManager navManager,
    required PhoneMediaService mediaService,
  })  : _bleService = bleService,
        _espStreamService = espStreamService,
        _navManager = navManager,
        _mediaService = mediaService {
    if (!kIsWeb && Platform.isAndroid) {
      WidgetsBinding.instance.addObserver(this);
      _initAndroidBridge();
    }
  }

  bool get isSupported => !kIsWeb && Platform.isAndroid;
  bool get isStreaming => _isStreaming;
  bool get isStarting => _isStarting;
  bool get wsConnected => _wsConnected;
  double get liveFps => _liveFps;
  int get liveFrameKb => _liveFrameKb;
  String get wsUrl => _wsUrl;
  String? get lastError => _lastError;

  String get cropMode => _cropMode;
  int get jpegQuality => _jpegQuality;
  int get targetFps => _targetFps;
  String get targetPackage => _targetPackage;
  bool get notificationAccessGranted => _notificationAccessGranted;

  void updateReferences({
    required BleService bleService,
    required EspStreamService espStreamService,
    required NavigationManager navManager,
    required PhoneMediaService mediaService,
  }) {
    _bleService = bleService;
    _espStreamService = espStreamService;
    _navManager = navManager;
    _mediaService = mediaService;
  }

  Future<void> _initAndroidBridge() async {
    await _loadPrefs();
    _bridgeChannel.setMethodCallHandler(_handleNativeMethodCall);
    _subscribeMediaNotifStream();
    await refreshNotificationAccess();
    try {
      final active = await _bridgeChannel.invokeMethod<bool>('isWazeStreamActive') ?? false;
      if (active != _isStreaming) {
        _isStreaming = active;
        _espStreamService.setExternalWazeStreamActive(active);
        if (active) _startNavKeepaliveTimer();
        notifyListeners();
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!isSupported) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(refreshNotificationAccess());
      unawaited(syncActiveStatus());
    }
  }

  Future<void> syncActiveStatus() async {
    if (!isSupported) return;
    try {
      final active = await _bridgeChannel.invokeMethod<bool>('isWazeStreamActive') ?? false;
      if (_isStreaming && !active) {
        await _handleStreamStopped(reason: 'service_inactive');
      }
    } catch (_) {}
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedCrop = prefs.getString(_prefCropMode);
      if (savedCrop == 'auto' || savedCrop == 'portrait' || savedCrop == 'landscape') {
        _cropMode = savedCrop!;
      }
      _jpegQuality = (prefs.getInt(_prefJpegQuality) ?? 68).clamp(50, 85);
      _targetFps = (prefs.getInt(_prefTargetFps) ?? 11).clamp(8, 15);
      final savedPkg = prefs.getString(_prefTargetPkg)?.trim();
      if (savedPkg != null && savedPkg.isNotEmpty) {
        _targetPackage = savedPkg;
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setCropMode(String mode) async {
    if (mode != 'auto' && mode != 'portrait' && mode != 'landscape') return;
    _cropMode = mode;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefCropMode, mode);
    } catch (_) {}
    await _pushConfigUpdateToService();
  }

  Future<void> setJpegQuality(int quality) async {
    _jpegQuality = quality.clamp(50, 85);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefJpegQuality, _jpegQuality);
    } catch (_) {}
    await _pushConfigUpdateToService();
  }

  Future<void> setTargetFps(int fps) async {
    _targetFps = fps.clamp(8, 15);
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefTargetFps, _targetFps);
    } catch (_) {}
    await _pushConfigUpdateToService();
  }

  Future<void> setTargetPackage(String pkg) async {
    final clean = pkg.trim().isEmpty ? 'com.waze' : pkg.trim();
    _targetPackage = clean;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefTargetPkg, clean);
    } catch (_) {}
  }

  Future<void> _pushConfigUpdateToService() async {
    if (!isSupported || !_isStreaming) return;
    try {
      await _bridgeChannel.invokeMethod('updateStreamConfig', {
        'cropMode': _cropMode,
        'jpegQuality': _jpegQuality,
        'fps': _targetFps,
      });
    } catch (_) {}
  }

  Future<void> refreshNotificationAccess() async {
    if (!isSupported) return;
    try {
      final granted = await _bridgeChannel.invokeMethod<bool>('isNotificationListenerEnabled') ?? false;
      if (_notificationAccessGranted != granted) {
        _notificationAccessGranted = granted;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> openNotificationAccessSettings() async {
    if (!isSupported) return;
    try {
      await _bridgeChannel.invokeMethod('openNotificationListenerSettings');
    } catch (_) {}
  }

  void _subscribeMediaNotifStream() {
    if (!isSupported) return;
    _eventSub?.cancel();
    _eventSub = _mediaNotifChannel.receiveBroadcastStream().listen(
      (dynamic event) {
        if (event is! Map) return;
        final data = Map<String, dynamic>.from(event);
        final eventType = data['eventType'] as String?;
        if (eventType == 'media') {
          _mediaService.applyBridgeMedia(data);
        } else if (eventType == 'notification') {
          final app = (data['app'] as String?)?.trim() ?? 'sms';
          final title = (data['title'] as String?)?.trim() ?? '';
          final text = (data['text'] as String?)?.trim() ?? '';
          _forwardNotificationToEsp32(app, title, text);
        }
      },
      onError: (_) {},
    );
  }

  void _forwardNotificationToEsp32(String app, String title, String text) {
    if (title.isEmpty && text.isEmpty) return;
    final sig = '$app|$title|$text';
    final now = DateTime.now();
    if (sig == _lastSmsSig && now.difference(_lastSmsAt).inMilliseconds < 2200) {
      return;
    }
    _lastSmsSig = sig;
    _lastSmsAt = now;

    if (!_bleService.isConnected) return;
    final cleanTitle = title.length > 42 ? '${title.substring(0, 39)}...' : title;
    final cleanMsg = text.length > 96 ? '${text.substring(0, 93)}...' : text;
    unawaited(
      _bleService.sendRawString(
        jsonEncode({
          'type': 'SMS',
          'app': app,
          'title': cleanTitle,
          'msg': cleanMsg,
        }),
      ),
    );
  }

  Future<dynamic> _handleNativeMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onWazeStreamStopped':
        final args = call.arguments is Map ? Map<String, dynamic>.from(call.arguments as Map) : const <String, dynamic>{};
        await _handleStreamStopped(reason: (args['reason'] as String?) ?? 'stopped');
        break;
      case 'onWazeStreamStats':
        final args = call.arguments is Map ? Map<String, dynamic>.from(call.arguments as Map) : const <String, dynamic>{};
        _isStreaming = (args['running'] as bool?) ?? _isStreaming;
        _wsConnected = (args['wsConnected'] as bool?) ?? _wsConnected;
        _wsUrl = (args['wsUrl'] as String?) ?? _wsUrl;
        _liveFps = ((args['fps'] as num?) ?? _liveFps).toDouble();
        _liveFrameKb = ((args['frameKb'] as num?) ?? _liveFrameKb).toInt();
        notifyListeners();
        break;
    }
  }

  Future<bool> startWazeStreamAndLaunch() async {
    if (!isSupported || _isStarting) return false;
    _isStarting = true;
    _lastError = null;
    notifyListeners();

    try {
      // 1. Pause Flutter internal map stream so ESP32 WebSocket :8080 is exclusively free
      _espStreamService.setExternalWazeStreamActive(true);
      _wsUrl = _espStreamService.resolvedEspWebSocketUrl;

      // 2. Switch ESP32-S3 to active navigation mode (nav = 1)
      await _sendNavStatePacket(isNav: true);

      // 3. Request MediaProjection permission & start WazeScreenStreamService + launch Waze
      final rawResult = await _bridgeChannel.invokeMethod<dynamic>('startWazeStream', {
        'wsUrl': _wsUrl,
        'cropMode': _cropMode,
        'jpegQuality': _jpegQuality,
        'fps': _targetFps,
        'targetPackage': _targetPackage,
      });

      final resMap = rawResult is Map ? Map<String, dynamic>.from(rawResult) : const <String, dynamic>{};
      final started = (resMap['started'] as bool?) ?? false;
      final launchedApp = (resMap['launchedApp'] as bool?) ?? false;

      if (!started) {
        final reason = (resMap['reason'] as String?) ?? 'permission_denied';
        _lastError = reason == 'permission_denied'
            ? 'Bạn đã từ chối quyền ghi màn hình.'
            : 'Không thể khởi động Waze Stream ($reason).';
        await _restoreEspIdleMode();
        return false;
      }

      _isStreaming = true;
      _startNavKeepaliveTimer();
      _bleService.logInfo(
        'Waze Stream bật -> $_wsUrl (crop=$_cropMode, q=$_jpegQuality%, ${_targetFps}fps)',
      );
      if (!launchedApp && _targetPackage.isNotEmpty) {
        _lastError = 'Đang stream màn hình (không tìm thấy gói "$_targetPackage", bạn hãy mở app Waze thủ công).';
      }
      return true;
    } catch (e) {
      _lastError = 'Lỗi bật Waze Stream: $e';
      await _restoreEspIdleMode();
      return false;
    } finally {
      _isStarting = false;
      notifyListeners();
    }
  }

  Future<void> stopWazeStream() async {
    if (!isSupported) return;
    try {
      await _bridgeChannel.invokeMethod('stopWazeStream');
    } catch (_) {}
    await _handleStreamStopped(reason: 'user_stopped');
  }

  Future<void> _handleStreamStopped({required String reason}) async {
    _navKeepaliveTimer?.cancel();
    _navKeepaliveTimer = null;
    if (_isStreaming || _wsConnected) {
      _isStreaming = false;
      _wsConnected = false;
      _liveFps = 0.0;
      _bleService.logInfo('Đã dừng Waze Stream ($reason), về đồng hồ chờ.');
    }
    await _restoreEspIdleMode();
    notifyListeners();
  }

  Future<void> _restoreEspIdleMode() async {
    _espStreamService.setExternalWazeStreamActive(false);
    await _sendNavStatePacket(isNav: false);
    if (_bleService.isConnected) {
      await _bleService.sendRawJson(jsonEncode({'type': 'RESTORE_IDLE_MAP'}));
      _navManager.sendPreviewPayloadToEsp32();
    }
  }

  Future<void> _sendNavStatePacket({required bool isNav}) async {
    final now = DateTime.now();
    final clock = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final bat = _bleService.lastKnownBattery;
    final payload = <String, dynamic>{
      'nav': isNav ? 1 : 0,
      'clock': clock,
      'bat': bat,
      if (_mediaService.hasMedia) ...{
        'song': _mediaService.songTitle,
        'artist': _mediaService.songArtist,
        'el': _mediaService.elapsedTime.round(),
        'dur': _mediaService.duration.round(),
      },
    };
    if (_bleService.isConnected) {
      await _bleService.sendRawJson(jsonEncode(payload));
    }
  }

  void _startNavKeepaliveTimer() {
    _navKeepaliveTimer?.cancel();
    _navKeepaliveTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_isStreaming) return;
      unawaited(_sendNavStatePacket(isNav: true));
    });
  }

  @override
  void dispose() {
    if (isSupported) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _eventSub?.cancel();
    _navKeepaliveTimer?.cancel();
    super.dispose();
  }
}
