import 'dart:async';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

class BleService {
  static final BleService _instance = BleService._internal();

  factory BleService() => _instance;

  BleService._internal() {
    _listenBleStatus();
  }

  final FlutterReactiveBle _ble = FlutterReactiveBle();

  static const String targetDeviceName = 'ChildTracker';

  final Uuid serviceUuid =
      Uuid.parse("80081f56-4cd9-4ddf-b6a7-9e6a4c390d09");

  final Uuid characteristicTxUuid =
      Uuid.parse("0bf25e6c-e637-4525-bfb8-1e90b6319e5b");

  final Uuid characteristicRxUuid =
      Uuid.parse("bde7e756-dafc-4f89-9142-9c3fc2035031");

  StreamSubscription<ConnectionStateUpdate>? _connectionSub;
  StreamSubscription<List<int>>? _notificationSub;
  StreamSubscription<DiscoveredDevice>? _reconnectScanSub;
  StreamSubscription<BleStatus>? _bleStatusSub;

  final StreamController<DeviceConnectionState> _connectionStateController =
      StreamController<DeviceConnectionState>.broadcast();

  Stream<DeviceConnectionState> get connectionState =>
      _connectionStateController.stream;

  final StreamController<String> _dataController =
      StreamController<String>.broadcast();

  Stream<String> get dataStream => _dataController.stream;

  String? connectedDeviceId;

  bool _isManualDisconnect = false;
  bool get isManualDisconnect => _isManualDisconnect;

  bool _isReconnecting = false;
  bool _isConnecting = false;
  bool _isSubscribed = false;

  void _listenBleStatus() {
    _bleStatusSub = _ble.statusStream.listen((status) async {
      if (status == BleStatus.poweredOff) {
        await disconnectDevice();
      }
    });
  }

  Stream<DiscoveredDevice> scanForDevices() {
    return _ble.scanForDevices(
      withServices: [serviceUuid],
      scanMode: ScanMode.lowLatency,
    );
  }

  Future<void> connectToDevice(String deviceId) async {
    if (_isConnecting) return;

    _isConnecting = true;

    final completer = Completer<void>();

    try {
      await _connectionSub?.cancel();
      await _notificationSub?.cancel();

      _notificationSub = null;
      _isSubscribed = false;
      _isManualDisconnect = false;

      connectedDeviceId = deviceId;

      _connectionSub = _ble
          .connectToDevice(
            id: deviceId,
            connectionTimeout: const Duration(seconds: 15),
          )
          .listen(
        (update) async {
          _connectionStateController.add(update.connectionState);

          if (update.connectionState == DeviceConnectionState.connected) {
            try {
              await _ble.requestMtu(deviceId: deviceId, mtu: 185);
            } catch (_) {}

            _isConnecting = false;
            _isReconnecting = false;

            if (!_isSubscribed) {
              subscribeToCharacteristic();
            }

            if (!completer.isCompleted) {
              completer.complete();
            }
          }

          if (update.connectionState == DeviceConnectionState.disconnected) {
            await _notificationSub?.cancel();
            _notificationSub = null;
            _isSubscribed = false;

            _connectionStateController
                .add(DeviceConnectionState.disconnected);

            if (!_isManualDisconnect) {
              _startReconnect();
            }
          }
        },
        onError: (_) async {
          _isConnecting = false;

          await _notificationSub?.cancel();
          _notificationSub = null;
          _isSubscribed = false;

          _connectionStateController.add(DeviceConnectionState.disconnected);

          if (!completer.isCompleted) {
            completer.completeError(Exception("Connection failed"));
          }

          if (!_isManualDisconnect) {
            _startReconnect();
          }
        },
      );

      return completer.future;
    } catch (_) {
      _isConnecting = false;
      rethrow;
    }
  }

  // FIX: Tambah timeout per attempt supaya tidak stuck selamanya
  // Sebelumnya Completer tidak punya timeout, jika connectToDevice()
  // gagal di tengah jalan maka completer tidak pernah complete
  // dan loop _startReconnect() berhenti tanpa retry
  Future<void> _startReconnect() async {
    if (_isReconnecting || _isManualDisconnect) return;

    _isReconnecting = true;

    while (_isReconnecting && !_isManualDisconnect) {
      try {
        await _reconnectScanSub?.cancel();
        _reconnectScanSub = null;

        final completer = Completer<void>();

        _reconnectScanSub = _ble.scanForDevices(
          withServices: [serviceUuid],
          scanMode: ScanMode.lowLatency,
        ).listen(
          (device) async {
            if (device.name == targetDeviceName &&
                !completer.isCompleted) {
              await _reconnectScanSub?.cancel();
              _reconnectScanSub = null;

              try {
                await connectToDevice(device.id);
                _isReconnecting = false;
                if (!completer.isCompleted) completer.complete();
              } catch (_) {
                // FIX: Jika connect gagal, complete dengan error
                // supaya loop tidak stuck, langsung retry
                if (!completer.isCompleted) {
                  completer.completeError(Exception("Connect failed"));
                }
              }
            }
          },
          onError: (_) {
            if (!completer.isCompleted) {
              completer.completeError(Exception("Scan error"));
            }
          },
        );

        // FIX: Timeout 15 detik per attempt
        // Jika dalam 15 detik tidak ketemu device, scan ulang dari awal
        await completer.future.timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            _reconnectScanSub?.cancel();
            _reconnectScanSub = null;
            throw TimeoutException("Scan timeout");
          },
        );
      } catch (_) {
        // Jeda 3 detik sebelum retry scan berikutnya
        await Future.delayed(const Duration(seconds: 3));
      }
    }
  }

  void subscribeToCharacteristic() {
    if (connectedDeviceId == null) return;
    if (_isSubscribed) return;

    final characteristic = QualifiedCharacteristic(
      serviceId: serviceUuid,
      characteristicId: characteristicTxUuid,
      deviceId: connectedDeviceId!,
    );

    _notificationSub = _ble.subscribeToCharacteristic(characteristic).listen(
      (data) {
        final value = String.fromCharCodes(data);
        _dataController.add(value);
      },
      onError: (_) async {
        _isSubscribed = false;

        await _notificationSub?.cancel();
        _notificationSub = null;

        if (!_isManualDisconnect) {
          _startReconnect();
        }
      },
    );

    _isSubscribed = true;
  }

  Future<void> writeToCharacteristic(List<int> value) async {
    if (connectedDeviceId == null) return;

    final characteristic = QualifiedCharacteristic(
      serviceId: serviceUuid,
      characteristicId: characteristicRxUuid,
      deviceId: connectedDeviceId!,
    );

    await _ble.writeCharacteristicWithResponse(
      characteristic,
      value: value,
    );
  }

  Future<void> disconnectDevice() async {
    _isManualDisconnect = true;
    _isReconnecting = false;
    _isConnecting = false;
    _isSubscribed = false;

    await _reconnectScanSub?.cancel();
    await _notificationSub?.cancel();
    await _connectionSub?.cancel();

    _reconnectScanSub = null;
    _notificationSub = null;
    _connectionSub = null;

    connectedDeviceId = null;

    _connectionStateController.add(DeviceConnectionState.disconnected);
  }

  void dispose() {
    _connectionSub?.cancel();
    _notificationSub?.cancel();
    _reconnectScanSub?.cancel();
    _bleStatusSub?.cancel();

    _dataController.close();
    _connectionStateController.close();
  }
}