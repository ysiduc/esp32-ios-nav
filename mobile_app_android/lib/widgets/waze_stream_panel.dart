import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../services/android_bridge_service.dart';
import '../services/ble_service.dart';

class WazeStreamControlPanel extends StatefulWidget {
  const WazeStreamControlPanel({super.key});

  @override
  State<WazeStreamControlPanel> createState() => _WazeStreamControlPanelState();
}

class _WazeStreamControlPanelState extends State<WazeStreamControlPanel> {
  bool _expanded = true;
  late final TextEditingController _pkgController;

  @override
  void initState() {
    super.initState();
    final bridge = context.read<AndroidBridgeService>();
    _pkgController = TextEditingController(text: bridge.targetPackage);
  }

  @override
  void dispose() {
    _pkgController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || !Platform.isAndroid) {
      return const SizedBox.shrink();
    }

    final bridge = context.watch<AndroidBridgeService>();
    final ble = context.watch<BleService>();
    final isStreaming = bridge.isStreaming;

    if (!_expanded) {
      return Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isStreaming
                ? const Color(0xFF0A2E25).withValues(alpha: 0.96)
                : Colors.white.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isStreaming
                  ? const Color(0xFF34C759)
                  : Colors.black.withValues(alpha: 0.08),
              width: isStreaming ? 1.5 : 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.14),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            children: [
              Icon(
                isStreaming ? Icons.cast_connected_rounded : Icons.directions_car_rounded,
                color: isStreaming ? const Color(0xFF34C759) : const Color(0xFF007AFF),
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isStreaming ? 'Đang stream Waze → ESP32' : 'Chế độ 2 App: Bridge Waze',
                      style: TextStyle(
                        color: isStreaming ? Colors.white : const Color(0xFF1C1C1E),
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                    Text(
                      isStreaming
                          ? '${bridge.liveFps.toStringAsFixed(1)} FPS • ${bridge.liveFrameKb} KB • ${bridge.wsConnected ? "WS OK" : "Đang nối WS"}'
                          : 'Bấm mở rộng để bật Stream & Mở Waze',
                      style: TextStyle(
                        color: isStreaming ? const Color(0xFFA7F3D0) : const Color(0xFF8E8E93),
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (isStreaming)
                TextButton(
                  onPressed: () => bridge.stopWazeStream(),
                  style: TextButton.styleFrom(
                    backgroundColor: const Color(0xFFFF3B30),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Dừng', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                ),
              const SizedBox(width: 6),
              IconButton(
                icon: Icon(
                  Icons.expand_less_rounded,
                  color: isStreaming ? Colors.white70 : const Color(0xFF3A3A3C),
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                onPressed: () => setState(() => _expanded = true),
              ),
            ],
          ),
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.97),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: isStreaming
                ? const Color(0xFF34C759)
                : const Color(0xFF007AFF).withValues(alpha: 0.25),
            width: isStreaming ? 1.6 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.14),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header row
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: isStreaming ? const Color(0xFF34C759) : const Color(0xFF0099FF),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    isStreaming ? Icons.cast_connected_rounded : Icons.screen_share_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Waze Stream Bridge (320×240)',
                        style: TextStyle(
                          color: Color(0xFF1C1C1E),
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        ),
                      ),
                      Text(
                        isStreaming
                            ? '${bridge.liveFps.toStringAsFixed(1)} FPS • ${bridge.liveFrameKb} KB • ${bridge.wsConnected ? "WebSocket OK" : "Chờ WebSocket ${bridge.wsUrl}"}'
                            : (ble.isConnected
                                ? 'BLE đã nối • Chế độ chờ đồng hồ (nav=0)'
                                : 'Chưa nối BLE • Có thể test WS qua Wi-Fi ESP32'),
                        style: TextStyle(
                          color: isStreaming ? const Color(0xFF16A34A) : const Color(0xFF8E8E93),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.expand_more_rounded, color: Color(0xFF8E8E93)),
                  tooltip: 'Thu gọn bảng điều khiển',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  onPressed: () => setState(() => _expanded = false),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // Crop mode selector
            Row(
              children: [
                _buildCropChip(bridge, 'auto', 'Tự động'),
                const SizedBox(width: 6),
                _buildCropChip(bridge, 'portrait', 'Cắt dọc (12%–68%)'),
                const SizedBox(width: 6),
                _buildCropChip(bridge, 'landscape', 'Toàn ngang'),
              ],
            ),
            const SizedBox(height: 10),

            // Quality & FPS sliders
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'JPEG: ${bridge.jpegQuality}%',
                        style: const TextStyle(color: Color(0xFF3A3A3C), fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                          overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                        ),
                        child: Slider(
                          value: bridge.jpegQuality.toDouble(),
                          min: 50,
                          max: 85,
                          divisions: 7,
                          activeColor: const Color(0xFF007AFF),
                          onChanged: (v) => bridge.setJpegQuality(v.round()),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tốc độ: ${bridge.targetFps} FPS',
                        style: const TextStyle(color: Color(0xFF3A3A3C), fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                          overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                        ),
                        child: Slider(
                          value: bridge.targetFps.toDouble(),
                          min: 8,
                          max: 15,
                          divisions: 7,
                          activeColor: const Color(0xFF34C759),
                          onChanged: (v) => bridge.setTargetFps(v.round()),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            // Package name & Notification Listener quick row
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: TextField(
                      controller: _pkgController,
                      onChanged: (v) => bridge.setTargetPackage(v),
                      style: const TextStyle(color: Color(0xFF1C1C1E), fontSize: 12, fontWeight: FontWeight.w600),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        prefixIcon: const Icon(Icons.apps_rounded, size: 16, color: Color(0xFF8E8E93)),
                        prefixIconConstraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                        hintText: 'com.waze (hoặc WazeMod)',
                        hintStyle: const TextStyle(color: Color(0xFFAEAEB2), fontSize: 11.5),
                        filled: true,
                        fillColor: const Color(0xFFF2F2F7),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => bridge.openNotificationAccessSettings(),
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: bridge.notificationAccessGranted
                          ? const Color(0xFF34C759).withValues(alpha: 0.14)
                          : const Color(0xFFFF9500).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: bridge.notificationAccessGranted
                            ? const Color(0xFF34C759).withValues(alpha: 0.5)
                            : const Color(0xFFFF9500).withValues(alpha: 0.5),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          bridge.notificationAccessGranted
                              ? Icons.notifications_active_rounded
                              : Icons.notifications_off_rounded,
                          size: 15,
                          color: bridge.notificationAccessGranted
                              ? const Color(0xFF16A34A)
                              : const Color(0xFFD97706),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          bridge.notificationAccessGranted ? 'TB & Nhạc OK' : 'Cấp quyền TB',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: bridge.notificationAccessGranted
                                ? const Color(0xFF15803D)
                                : const Color(0xFFB45309),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),

            if (bridge.lastError != null) ...[
              const SizedBox(height: 6),
              Text(
                bridge.lastError!,
                style: const TextStyle(color: Color(0xFFFF3B30), fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: 10),

            // Primary Action Buttons
            Row(
              children: [
                if (!isStreaming)
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: bridge.isStarting ? null : () => bridge.startWazeStreamAndLaunch(),
                      icon: bridge.isStarting
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.play_arrow_rounded, size: 20),
                      label: Text(
                        bridge.isStarting ? 'Đang xin quyền ghi hình...' : 'Bật Stream & Mở Waze',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF007AFF),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        elevation: 0,
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => bridge.stopWazeStream(),
                      icon: const Icon(Icons.stop_circle_rounded, size: 20),
                      label: const Text(
                        'Dừng Stream (Về đồng hồ)',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF3B30),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        elevation: 0,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCropChip(AndroidBridgeService bridge, String mode, String label) {
    final selected = bridge.cropMode == mode;
    return Expanded(
      child: GestureDetector(
        onTap: () => bridge.setCropMode(mode),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFF007AFF).withValues(alpha: 0.12) : const Color(0xFFF2F2F7),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? const Color(0xFF007AFF) : Colors.transparent,
              width: 1.2,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: selected ? const Color(0xFF007AFF) : const Color(0xFF3A3A3C),
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}
