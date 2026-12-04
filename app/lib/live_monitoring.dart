import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:geolocator/geolocator.dart';
import 'services/ble_service.dart';
import 'services/location_history_services.dart';
import 'services/notification_service.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'map_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final BleService _bleService = BleService();

  bool? _isSafe;
  int _currentIndex = 0;
  String _lastData = '';
  String _lastUpdate = '-';

  double? _lastLat;
  double? _lastLng;
  bool _isLoadingGps = false;
  int _gpsPointCount = 0;
  String _connectionType = 'Unknown';

  double? _distanceMeters;
  Timer? _distanceTimer;

  final List<LatLng> _routePoints = [];

  StreamSubscription<DeviceConnectionState>? _connSub;
  StreamSubscription<String>? _dataSub;
  StreamSubscription<DatabaseEvent>? _rtdbSub;
  Timer? _watchdogTimer;

  bool _dangerNotificationShown = false;
  bool _sosHandled = false;

  @override
  void initState() {
    super.initState();

    if (_bleService.connectedDeviceId != null) {
      _isSafe = true;
      _connectionType = 'BLE';
    } else {
      _isSafe = false;
      _connectionType = 'GSM';
      _startRtdbListener();
    }

    _connSub = _bleService.connectionState.listen((state) async {
      if (!mounted) return;

      if (state == DeviceConnectionState.connected) {
        setState(() {
          _isSafe = true;
          _connectionType = 'BLE';
          _distanceMeters = null;
        });

        _dangerNotificationShown = false;
        _stopRtdbListener();
        _stopDistanceTimer();

        await NotificationService.cancelAlertNotification();
        await NotificationService.showSafeNotification();
      } else if (state == DeviceConnectionState.disconnected) {
        _watchdogTimer?.cancel();

        if (_bleService.isManualDisconnect) {
          setState(() {
            _isSafe = null;
            _connectionType = 'Disconnected';
            _distanceMeters = null;
          });

          _dangerNotificationShown = false;
          _stopRtdbListener();
          _stopDistanceTimer();
          await NotificationService.cancelAllNotifications();
        } else {
          setState(() {
            _isSafe = false;
            _connectionType = 'GSM';
          });

          _startRtdbListener();
          _startDistanceTimer();

          if (!_dangerNotificationShown) {
            await NotificationService.showDangerNotification();
            _dangerNotificationShown = true;
          }
        }
      }
    });

    _dataSub = _bleService.dataStream.listen((data) async {
      if (!mounted) return;

      _watchdogTimer?.cancel();
      _watchdogTimer = Timer(const Duration(seconds: 5), () async {
        if (mounted && _isSafe == true) {
          setState(() {
            _isSafe = false;
            _connectionType = 'GSM';
          });

          _startRtdbListener();
          _startDistanceTimer();

          if (!_dangerNotificationShown) {
            await NotificationService.showDangerNotification();
            _dangerNotificationShown = true;
          }
        }
      });

      final now = TimeOfDay.now();
      final timeStr =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

      if (data.startsWith('SOS:')) {
        await NotificationService.showSosNotification();
        setState(() {
          _lastData = '🆘 SOS diterima via BLE!';
          _lastUpdate = timeStr;
        });

        try {
          final coords = data.substring(4).split(',');
          if (coords.length == 2) {
            final lat = double.parse(coords[0]);
            final lng = double.parse(coords[1]);
            if (lat != 0.0 && lng != 0.0) {
              _lastLat = lat;
              _lastLng = lng;
              _routePoints.add(LatLng(lat, lng));
              await LocationHistoryService.saveLocation(
                  lat: lat, long: lng, timeOverride: timeStr);
              _updateDistance();
              setState(() {
                _gpsPointCount = _routePoints.length;
              });
            }
          }
        } catch (_) {}
        return;
      }

      try {
        double? parsedLat;
        double? parsedLng;

        final latMatch = RegExp(r'(?:LAT:|lat:)([-\d.]+)', caseSensitive: false)
            .firstMatch(data);
        final lngMatch =
            RegExp(r'(?:LNG:|lng:)([-\d.]+)', caseSensitive: false)
                .firstMatch(data);

        if (latMatch != null && lngMatch != null) {
          parsedLat = double.tryParse(latMatch.group(1)!);
          parsedLng = double.tryParse(lngMatch.group(1)!);
        }

        if (parsedLat != null && parsedLng != null) {
          _lastLat = parsedLat;
          _lastLng = parsedLng;
          _routePoints.add(LatLng(parsedLat, parsedLng));
          await LocationHistoryService.saveLocation(
              lat: parsedLat, long: parsedLng, timeOverride: timeStr);
          _updateDistance();
          setState(() {
            _gpsPointCount = _routePoints.length;
            _lastData =
                'LAT:${parsedLat!.toStringAsFixed(6)}, LNG:${parsedLng!.toStringAsFixed(6)}';
            _lastUpdate = timeStr;
          });
          return;
        }
      } catch (_) {}

      setState(() {
        _lastData = data;
        _lastUpdate = timeStr;
      });
    });
  }

  Future<Position?> _getUserLocation() async {
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) return null;

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) return null;
    }
    if (permission == LocationPermission.deniedForever) return null;

    return await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
    );
  }

  Future<void> _updateDistance() async {
    if (_lastLat == null || _lastLng == null) return;

    final userPos = await _getUserLocation();
    if (userPos == null || !mounted) return;

    final distance = Geolocator.distanceBetween(
      userPos.latitude,
      userPos.longitude,
      _lastLat!,
      _lastLng!,
    );

    setState(() {
      _distanceMeters = distance;
    });
  }

  void _startDistanceTimer() {
    _distanceTimer?.cancel();
    _updateDistance();
    _distanceTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _updateDistance();
    });
  }

  void _stopDistanceTimer() {
    _distanceTimer?.cancel();
    _distanceTimer = null;
    _distanceMeters = null;
  }

  Future<void> _openHistoryMap() async {
    final history = await LocationHistoryService.getHistory();

    if (!mounted) return;

    if (history.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Belum ada riwayat lokasi'),
          backgroundColor: const Color(0xFFFF7BAC),
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          margin: const EdgeInsets.all(16),
        ),
      );
      return;
    }

    final allPoints = history
        .map((e) => {'lat': e['lat'] as String, 'long': e['long'] as String})
        .toList();

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MapScreen(allPoints: allPoints),
      ),
    );
  }

  String _formatDistance(double meter) {
    if (meter < 1000) {
      return '${meter.toStringAsFixed(0)} m';
    } else {
      return '${(meter / 1000).toStringAsFixed(1)} km';
    }
  }

  void _startRtdbListener() {
  _rtdbSub?.cancel();

  setState(() {
    _isLoadingGps = true;
  });

  final rootRef = FirebaseDatabase.instanceFor(
    app: Firebase.app(),
    databaseURL: 'https://cast-firebase-d5c59-default-rtdb.firebaseio.com',
  ).ref();

  _rtdbSub = rootRef.onValue.listen((event) async {
    if (!mounted) return;

    final raw = event.snapshot.value;
    if (raw == null || raw is! Map) return;

    final rootMap = Map<String, dynamic>.from(raw);


    const nodeKey = 't2Wl2STMAdyo606nFFIOGLhbBn2ibbjJDhbdy1At';
    if (rootMap.containsKey(nodeKey) && rootMap[nodeKey] is Map) {
      final nodeMap = Map<String, dynamic>.from(rootMap[nodeKey] as Map);
      await LocationHistoryService.importFromFirebase(nodeMap);


      final sortedEntries = nodeMap.entries.toList()
        ..sort((a, b) => b.key.compareTo(a.key));

      for (final entry in sortedEntries) {
        final data = Map<String, dynamic>.from(entry.value as Map);
        if (data['gpsFixed'] == false) continue;

        final lat = data['lat'];
        final long = data['lng'] ?? data['long'];
        if (lat == null || long == null) continue;

        final latDouble = (lat as num).toDouble();
        final longDouble = (long as num).toDouble();

        _lastLat = latDouble;
        _lastLng = longDouble;

        if (!_routePoints.contains(LatLng(latDouble, longDouble))) {
          _routePoints.add(LatLng(latDouble, longDouble));
        }

        _updateDistance();

        final now = TimeOfDay.now();
        final timeStr =
            '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

        setState(() {
          _isLoadingGps = false;
          _gpsPointCount = _routePoints.length;
          _lastData =
              'LAT:${latDouble.toStringAsFixed(6)}, LNG:${longDouble.toStringAsFixed(6)}';
          _lastUpdate = timeStr;
        });
        break;
      }
    }

   
    final sos = rootMap['sos'];
    if (sos == true && !_sosHandled) {
      _sosHandled = true;
      await NotificationService.showSosNotification();
      Future.delayed(const Duration(seconds: 60), () => _sosHandled = false);
    }


    final gpsFixed = rootMap['gpsFixed'];
    final lat = rootMap['lat'];
    final long = rootMap['lng'] ?? rootMap['long'];

    if (lat == null || long == null || gpsFixed == false) {
      if (_lastLat == null) {
        setState(() {
          _isLoadingGps = true;
          _lastData = 'Menunggu sinyal GPS...';
        });
      }
      return;
    }

    final latDouble = (lat as num).toDouble();
    final longDouble = (long as num).toDouble();

    _lastLat = latDouble;
    _lastLng = longDouble;
    _routePoints.add(LatLng(latDouble, longDouble));
    _gpsPointCount = _routePoints.length;

    await LocationHistoryService.saveLocation(lat: latDouble, long: longDouble);
    _updateDistance();

    final now = TimeOfDay.now();
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    setState(() {
      _isLoadingGps = false;
      _lastData =
          'LAT:${latDouble.toStringAsFixed(6)}, LNG:${longDouble.toStringAsFixed(6)}';
      _lastUpdate = timeStr;
    });
  });
}

  void _stopRtdbListener() {
    _rtdbSub?.cancel();
    _rtdbSub = null;
  }

  @override
  void dispose() {
    _connSub?.cancel();
    _dataSub?.cancel();
    _watchdogTimer?.cancel();
    _distanceTimer?.cancel();
    _stopRtdbListener();
    super.dispose();
  }

  List<Color> get _cardColors {
    if (_isSafe == null) {
      return [const Color(0xFFB0BEC5), const Color(0xFF90A4AE)];
    } else if (_isSafe == true) {
      return [const Color(0xFF56E39F), const Color(0xFF20C97E)];
    } else {
      return [const Color(0xFFFF7BAC), const Color(0xFFFF4D88)];
    }
  }

  Color get _shadowColor {
    if (_isSafe == null) return const Color(0xFF90A4AE);
    if (_isSafe == true) return const Color(0xFF20C97E);
    return const Color(0xFFFF4D88);
  }

  void _onNavTap(int index) {
    if (index == 0) {
      setState(() => _currentIndex = 0);
    } else if (index == 1) {
      setState(() => _currentIndex = 1);
      Navigator.pushNamed(
        context,
        '/map',
        arguments: {
          'latitude': _lastLat,
          'longitude': _lastLng,
          'routePoints': _routePoints,
        },
      ).then((_) {
        if (mounted) setState(() => _currentIndex = 0);
      });
    } else if (index == 2) {
      setState(() => _currentIndex = 2);
      Navigator.pushNamed(context, '/history').then((_) {
        if (mounted) setState(() => _currentIndex = 0);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FC),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Halo, Orang Tua 👋',
                        style: TextStyle(fontSize: 13, color: Colors.grey[500]),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Live Monitoring',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF2D2D2D),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      if (_isSafe != null)
                        GestureDetector(
                          onTap: () async {
                            _watchdogTimer?.cancel();
                            _stopRtdbListener();
                            _stopDistanceTimer();
                            await _bleService.disconnectDevice();
                            if (mounted) {
                              Navigator.pushReplacementNamed(
                                context,
                                '/connect',
                              );
                            }
                          },
                          child: Container(
                            width: 44,
                            height: 44,
                            margin: const EdgeInsets.only(right: 10),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.06),
                                  blurRadius: 10,
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.bluetooth_disabled_rounded,
                              color: Color(0xFFFF4D88),
                              size: 20,
                            ),
                          ),
                        ),
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 10,
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.notifications_none_rounded,
                          color: Color(0xFF2D2D2D),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 24),
              AnimatedContainer(
                duration: const Duration(milliseconds: 500),
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: _cardColors,
                  ),
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: _shadowColor.withValues(alpha: 0.3),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: Colors.white,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              const Text(
                                'Live',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Spacer(),
                        Text(
                          _isSafe == null
                              ? '⚪ Tidak Aktif'
                              : _isSafe!
                                  ? '🟢 BLE Terhubung'
                                  : '🔴 Mode GSM',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Text(
                      _isSafe == null
                          ? '📵  Perangkat\nBelum Terhubung'
                          : _isSafe!
                              ? '✅  Anak dalam\nZona Aman'
                              : '⚠️  Anak di luar\nJangkauan',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _isSafe == null
                          ? 'Hubungkan perangkat tracker terlebih dahulu'
                          : _isSafe!
                              ? 'Bluetooth terhubung • Terakhir: $_lastUpdate'
                              : 'Mode GPS aktif • Data via GSM • $_lastUpdate',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: 13,
                      ),
                    ),
                    if (_isSafe == true && _lastData.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          '📟 $_lastData',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                    if (_isSafe == false) ...[
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            if (_isLoadingGps)
                              const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            else
                              const Icon(
                                Icons.location_on_rounded,
                                color: Colors.white,
                                size: 16,
                              ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _lastData.isNotEmpty
                                    ? _lastData
                                    : 'Menunggu data GPS...',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_distanceMeters != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.social_distance_rounded,
                                color: Colors.white,
                                size: 16,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Estimasi jarak: ${_formatDistance(_distanceMeters!)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: _QuickActionCard(
                      icon: Icons.map_rounded,
                      label: 'View Map',
                      color: const Color(0xFFE8F4FD),
                      iconColor: const Color(0xFF4A90D9),
                      onTap: () {
                        Navigator.pushNamed(
                          context,
                          '/map',
                          arguments: {
                            'latitude': _lastLat,
                            'longitude': _lastLng,
                            'routePoints': _routePoints,
                          },
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _QuickActionCard(
                      icon: Icons.history_rounded,
                      label: 'History',
                      color: const Color(0xFFFFF0F5),
                      iconColor: const Color(0xFFFF7BAC),
                      onTap: () => Navigator.pushNamed(context, '/history'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 12,
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(
                          Icons.analytics_rounded,
                          color: Color(0xFFFF7BAC),
                          size: 20,
                        ),
                        SizedBox(width: 8),
                        Text(
                          'Live Statistics',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF2D2D2D),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: _StatusInfoCard(
                            label: 'Update',
                            value: _lastUpdate,
                            icon: Icons.access_time_filled_rounded,
                            valueColor: const Color(0xFF4A90D9),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _StatusInfoCard(
                            label: 'Tracking',
                            value: '$_gpsPointCount Titik',
                            icon: Icons.route_rounded,
                            valueColor: const Color(0xFFFF7BAC),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: _StatusInfoCard(
                            label: 'Koneksi',
                            value: _connectionType,
                            icon: Icons.wifi_tethering_rounded,
                            valueColor: _connectionType == 'BLE'
                                ? const Color(0xFF20C97E)
                                : const Color(0xFFFF4D88),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _StatusInfoCard(
                            label: 'Jarak',
                            value: _distanceMeters != null
                                ? _formatDistance(_distanceMeters!)
                                : '-',
                            icon: Icons.social_distance_rounded,
                            valueColor: _distanceMeters != null
                                ? const Color(0xFFFF7BAC)
                                : const Color(0xFF9E9E9E),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              const Text(
                'Status Perangkat',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF2D2D2D),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _StatusInfoCard(
                      label: 'Bluetooth',
                      value: _isSafe == null
                          ? 'Tidak Aktif'
                          : _isSafe!
                              ? 'Terhubung'
                              : 'Terputus',
                      icon: Icons.bluetooth_rounded,
                      valueColor: _isSafe == null
                          ? const Color(0xFF9E9E9E)
                          : _isSafe!
                              ? const Color(0xFF20C97E)
                              : const Color(0xFFFF4D88),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _StatusInfoCard(
                      label: 'GPS',
                      value: _isSafe == false ? 'Aktif' : 'Standby',
                      icon: Icons.gps_fixed_rounded,
                      valueColor: _isSafe == false
                          ? const Color(0xFF4A90D9)
                          : const Color(0xFF9E9E9E),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _StatusInfoCard(
                      label: 'GSM',
                      value: _isSafe == false ? 'Aktif' : 'Standby',
                      icon: Icons.signal_cellular_alt_rounded,
                      valueColor: _isSafe == false
                          ? const Color(0xFF4A90D9)
                          : const Color(0xFF9E9E9E),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _BottomNav(
        currentIndex: _currentIndex,
        onTap: _onNavTap,
      ),
    );
  }
}

class _QuickActionCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final Color iconColor;
  final VoidCallback onTap;

  const _QuickActionCard({
    required this.icon,
    required this.label,
    required this.color,
    required this.iconColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 12,
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 12),
            Text(
              label,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF2D2D2D),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusInfoCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color valueColor;

  const _StatusInfoCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Colors.grey[400]),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: valueColor,
            ),
          ),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 11, color: Colors.grey[400])),
        ],
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;

  const _BottomNav({required this.currentIndex, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 20,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _NavItem(
                icon: Icons.home_rounded,
                label: 'Home',
                isActive: currentIndex == 0,
                onTap: () => onTap(0),
              ),
              _NavItem(
                icon: Icons.map_rounded,
                label: 'Map',
                isActive: currentIndex == 1,
                onTap: () => onTap(1),
              ),
              _NavItem(
                icon: Icons.history_rounded,
                label: 'History',
                isActive: currentIndex == 2,
                onTap: () => onTap(2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.isActive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: isActive
                  ? const Color(0xFFFF7BAC).withValues(alpha: 0.12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              icon,
              color: isActive ? const Color(0xFFFF7BAC) : Colors.grey[400],
              size: 22,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
              color: isActive ? const Color(0xFFFF7BAC) : Colors.grey[400],
            ),
          ),
        ],
      ),
    );
  }
}