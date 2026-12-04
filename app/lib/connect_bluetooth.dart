import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:permission_handler/permission_handler.dart';
import 'services/ble_service.dart';

class ConnectBluetoothScreen extends StatefulWidget {
  const ConnectBluetoothScreen({super.key});

  @override
  State<ConnectBluetoothScreen> createState() =>
      _ConnectBluetoothScreenState();
}

class _ConnectBluetoothScreenState extends State<ConnectBluetoothScreen>
    with SingleTickerProviderStateMixin {
  final BleService _bleService = BleService();

  static const String _targetDeviceName = 'ChildTracker';

  StreamSubscription<DiscoveredDevice>? _scanSub;
  StreamSubscription<DeviceConnectionState>? _connectionSub;

  Timer? _scanTimer;

  bool _isScanning = false;
  bool _isConnecting = false;
  bool _isConnected = false;

  String? _errorMessage;

  late AnimationController _pulseController;
  late Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);

    _pulseAnim = Tween<double>(begin: 0.95, end: 1.05).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _connectionSub = _bleService.connectionState.listen((state) {
      if (!mounted) return;

      if (state == DeviceConnectionState.connecting) {
        setState(() {
          _isConnecting = true;
          _isScanning = false;
        });
      }

      if (state == DeviceConnectionState.connected) {
        setState(() {
          _isScanning = false;
          _isConnecting = false;
          _isConnected = true;
          _errorMessage = null;
        });
      }

      // FIX: Bedakan antara disconnect biasa vs sedang reconnect
      // Sebelumnya UI langsung tunjukkan error "menyambungkan ulang"
      // padahal _startReconnect() di BleService sudah handle retry otomatis
      // Jadi UI cukup tunjukkan status "mencari perangkat..." saja
      if (state == DeviceConnectionState.disconnected &&
          !_bleService.isManualDisconnect) {
        setState(() {
          _isConnected = false;
          _isConnecting = true;
          _errorMessage = 'Sedang mencari perangkat...';
        });
      }
    });

    _checkPermissionsAndScan();
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _scanSub?.cancel();
    _scanTimer?.cancel();
    _connectionSub?.cancel();
    super.dispose();
  }

  Future<void> _checkPermissionsAndScan() async {
    final permissions = [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.location,
    ];

    for (var p in permissions) {
      if (await p.isDenied) {
        await p.request();
      }

      if (await p.isPermanentlyDenied) {
        openAppSettings();
      }
    }

    _startScan();
  }

  void _startScan() {
    setState(() {
      _isScanning = true;
      _isConnecting = false;
      _isConnected = false;
      _errorMessage = null;
    });

    _scanSub?.cancel();
    _scanTimer?.cancel();

    _scanSub = _bleService.scanForDevices().listen(
      (device) {
        if (device.name == _targetDeviceName &&
            !_isConnecting &&
            !_isConnected) {
          _scanSub?.cancel();
          _scanTimer?.cancel();
          _connect(device);
        }
      },
      onError: (_) {
        if (!mounted) return;

        setState(() {
          _isScanning = false;
          _errorMessage = 'Scan gagal. Pastikan Bluetooth aktif.';
        });
      },
    );

    _scanTimer = Timer(
      const Duration(seconds: 15),
      () {
        if (!mounted) return;

        if (!_isConnected && !_isConnecting) {
          _scanSub?.cancel();

          setState(() {
            _isScanning = false;
            _errorMessage =
                'Perangkat "$_targetDeviceName" tidak ditemukan.\nPastikan tracker menyala.';
          });
        }
      },
    );
  }

  Future<void> _connect(DiscoveredDevice device) async {
    setState(() {
      _isScanning = false;
      _isConnecting = true;
      _errorMessage = null;
    });

    try {
      await _bleService.connectToDevice(device.id);

      if (!mounted) return;

      setState(() {
        _isConnecting = false;
        _isConnected = true;
      });
    } catch (_) {
      if (!mounted) return;

      setState(() {
        _isConnecting = false;
        _errorMessage = 'Koneksi gagal, coba lagi.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isBusy = _isScanning || _isConnecting;

    return Scaffold(
      backgroundColor: const Color(0xFFFAFAFA),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const SizedBox(height: 40),

              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.06),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  child: IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                    onPressed: () => Navigator.pop(context),
                  ),
                ),
              ),

              const SizedBox(height: 36),

              const Text(
                'Hubungkan\nPerangkat',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF2D2D2D),
                  height: 1.2,
                ),
              ),

              const SizedBox(height: 10),

              Text(
                _isConnected
                    ? 'Perangkat berhasil tersambung!'
                    : 'Pastikan Bluetooth aktif dan\nperangkat tracker menyala',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  color: Color(0xFF9E9E9E),
                  height: 1.5,
                ),
              ),

              const SizedBox(height: 50),

              AnimatedBuilder(
                animation: _pulseAnim,
                builder: (context, child) => Transform.scale(
                  scale: isBusy ? _pulseAnim.value : 1.0,
                  child: child,
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 180,
                      height: 180,
                      decoration: BoxDecoration(
                        color: _isConnected
                            ? const Color(0xFFD6FFE8)
                            : const Color(0xFFFFE4EE),
                        shape: BoxShape.circle,
                      ),
                    ),
                    Container(
                      width: 140,
                      height: 140,
                      decoration: BoxDecoration(
                        color: _isConnected
                            ? const Color(0xFF4CAF50).withValues(alpha: 0.15)
                            : const Color(0xFFFF7BAC).withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                    ),
                    Container(
                      width: 100,
                      height: 100,
                      decoration: BoxDecoration(
                        color: _isConnected
                            ? const Color(0xFF4CAF50)
                            : const Color(0xFFFF7BAC),
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: (_isConnected
                                    ? const Color(0xFF4CAF50)
                                    : const Color(0xFFFF7BAC))
                                .withValues(alpha: 0.3),
                            blurRadius: 20,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Icon(
                        _isConnected
                            ? Icons.check_rounded
                            : Icons.bluetooth_rounded,
                        color: Colors.white,
                        size: 44,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 32),

              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: _isConnected
                    ? Column(
                        key: const ValueKey('connected'),
                        children: [
                          const Text(
                            'Perangkat Tersambung!',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF4CAF50),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '$_targetDeviceName • BLE',
                            style: TextStyle(fontSize: 13, color: Colors.grey[500]),
                          ),
                        ],
                      )
                    : Text(
                        key: ValueKey(isBusy ? 'busy' : 'idle'),
                        _isScanning
                            ? 'Mencari "$_targetDeviceName"...'
                            : _isConnecting
                                ? 'Menghubungkan...'
                                : 'Tekan tombol untuk memulai',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 15, color: Colors.grey[500]),
                      ),
              ),

              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.redAccent,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],

              const Spacer(),

              if (!_isConnected)
                SizedBox(
                  width: double.infinity,
                  height: 56,
                  child: ElevatedButton(
                    onPressed: isBusy ? null : _startScan,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF7BAC),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor:
                          const Color(0xFFFF7BAC).withValues(alpha: 0.5),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    child: isBusy
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.5,
                              color: Colors.white,
                            ),
                          )
                        : const Text(
                            'Scan Perangkat',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                  ),
                )
              else
                SizedBox(
                  width: double.infinity,
                  height: 56,
                  child: ElevatedButton(
                    onPressed: () =>
                        Navigator.pushReplacementNamed(context, '/home'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF4CAF50),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    child: const Text(
                      'Mulai Monitoring',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),

              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }
}