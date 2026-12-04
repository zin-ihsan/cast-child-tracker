import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geocoding/geocoding.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'services/location_history_services.dart';




class MapScreen extends StatefulWidget {
  final double? latitude;
  final double? longitude;
  final List<Map<String, String>>? allPoints;

  const MapScreen({
    super.key,
    this.latitude,
    this.longitude,
    this.allPoints,
  });

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen>
    with SingleTickerProviderStateMixin {
  
  GoogleMapController? _mapController;
  bool _cameraFollowing = true; 

  
  LatLng? _currentPos;     
  LatLng? _previousPos;    
  String? _address;
  bool _isLoadingAddress = false;
  bool _isLoadingGps = true;
  bool _gpsFixed = false;
  String _lastUpdate = '-';

  
  final List<LatLng> _trail = [];


  Set<Marker> _historyMarkers = {};
  Set<Polyline> _historyPolylines = {};


  late AnimationController _animController;
  late Animation<double> _anim;
  Timer? _animTimer;

  
  StreamSubscription<DatabaseEvent>? _rtdbSub;

  bool get _isLiveMode =>
      widget.latitude != null || widget.longitude != null;

  @override
  void initState() {
    super.initState();

    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    );
    _anim = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeInOut,
    );

    if (_isLiveMode) {
  
      if (widget.latitude != null && widget.longitude != null) {
        _currentPos = LatLng(widget.latitude!, widget.longitude!);
        _trail.add(_currentPos!);
        _isLoadingGps = false;
        _gpsFixed = true;
        _fetchAddress(_currentPos!);
      }
      _startFirebaseListener();
    } else if (widget.allPoints != null && widget.allPoints!.isNotEmpty) {
      _buildHistoryView(widget.allPoints!);
    }
  }

  @override
  void dispose() {
    _rtdbSub?.cancel();
    _animController.dispose();
    _animTimer?.cancel();
    _mapController?.dispose();
    super.dispose();
  }



  void _startFirebaseListener() {
    final ref = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL:
          'https://cast-firebase-d5c59-default-rtdb.firebaseio.com',
    ).ref('t2Wl2STMAdyo606nFFIOGLhbBn2ibbjJDhbdy1At');

    _rtdbSub = ref.onValue.listen((event) {
      if (!mounted) return;

      final raw = event.snapshot.value;
      if (raw == null || raw is! Map) return;

      
      final entries = raw.entries
          .map((e) => MapEntry(
              e.key.toString(), Map<String, dynamic>.from(e.value as Map)))
          .toList()
        ..sort((a, b) => a.key.compareTo(b.key));

      if (entries.isEmpty) return;

      final data = entries.last.value;
      final gpsFixed = data['gpsFixed'];

      if (gpsFixed == false) {
        setState(() {
          _isLoadingGps = true;
          _gpsFixed = false;
        });
        return;
      }

      final lat = data['lat'];
      final long = data['long'];
      if (lat == null || long == null) return;

      final newPos = LatLng(
        (lat as num).toDouble(),
        (long as num).toDouble(),
      );

      final now = TimeOfDay.now();
      final timeStr =
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

      
      if (_currentPos != null &&
          (_currentPos!.latitude != newPos.latitude ||
              _currentPos!.longitude != newPos.longitude)) {
        _animateMarker(_currentPos!, newPos);
        _trail.add(newPos);
        LocationHistoryService.saveLocation(
          lat: newPos.latitude,
          long: newPos.longitude,
        );
      }

      setState(() {
        _previousPos = _currentPos;
        _currentPos = newPos;
        _isLoadingGps = false;
        _gpsFixed = true;
        _lastUpdate = timeStr;
      });

      // Auto-follow kamera
      if (_cameraFollowing && _mapController != null) {
        _mapController!.animateCamera(
          CameraUpdate.newLatLng(newPos),
        );
      }

     
      _fetchAddress(newPos);
    });
  }

  void _animateMarker(LatLng from, LatLng to) {
    _animController.reset();

    _animTimer?.cancel();
    _animTimer = Timer.periodic(const Duration(milliseconds: 16), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final t = _anim.value;
      final interpolated = LatLng(
        _lerpDouble(from.latitude, to.latitude, t),
        _lerpDouble(from.longitude, to.longitude, t),
      );
      setState(() {
        _currentPos = interpolated;
      });
      if (t >= 1.0) timer.cancel();
    });

    _animController.forward();
  }

  double _lerpDouble(double a, double b, double t) => a + (b - a) * t;

  Future<void> _fetchAddress(LatLng pos) async {
    setState(() => _isLoadingAddress = true);
    try {
      final placemarks = await placemarkFromCoordinates(
        pos.latitude,
        pos.longitude,
      );
      if (!mounted) return;
      if (placemarks.isNotEmpty) {
        final p = placemarks.first;
        setState(() {
          _address =
              '${p.street ?? ''}, ${p.subLocality ?? ''}, ${p.locality ?? ''}';
          _isLoadingAddress = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingAddress = false);
    }
  }



  // Buat numbered marker bitmap (lingkaran dengan nomor di tengah)
  Future<BitmapDescriptor> _makeNumberedMarker(int number, bool isFirst, bool isLast) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const size = 52.0;
    const radius = size / 2;

    // Shadow
    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.25)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);
    canvas.drawCircle(const Offset(radius, radius + 2), radius - 4, shadowPaint);

    // Background circle
    final bgPaint = Paint()
      ..color = isFirst
          ? const Color(0xFF4CAF50)      // hijau = titik awal
          : isLast
              ? const Color(0xFFFF4D88)  // pink = titik akhir / terbaru
              : const Color(0xFFFF7BAC); // pink muda = titik tengah
    canvas.drawCircle(const Offset(radius, radius), radius - 4, bgPaint);

    // White border
    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawCircle(const Offset(radius, radius), radius - 4, borderPaint);

    // Nomor text
    final textPainter = TextPainter(
      text: TextSpan(
        text: '$number',
        style: TextStyle(
          color: Colors.white,
          fontSize: number > 99 ? 13 : 16,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    textPainter.layout();
    textPainter.paint(
      canvas,
      Offset(radius - textPainter.width / 2, radius - textPainter.height / 2),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(size.toInt(), size.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(byteData!.buffer.asUint8List());
  }

  // Fetch snap-to-road via OSRM (gratis, no API key)
  // Dibagi per 25 koordinat karena OSRM ada batas URL length
  Future<List<LatLng>> _fetchDirectionsRoute(List<LatLng> points) async {
    if (points.length < 2) return points;

    final List<LatLng> fullRoute = [];

    for (int start = 0; start < points.length - 1; start += 24) {
      final end = math.min(start + 24, points.length - 1);
      final chunk = points.sublist(start, end + 1);
      if (chunk.length < 2) break;

      final coords = chunk
          .map((p) => '${p.longitude},${p.latitude}')
          .join(';');

      final uri = Uri.parse(
        'https://router.project-osrm.org/route/v1/foot/$coords'
        '?overview=full&geometries=polyline',
      );

      try {
        final response = await http.get(uri).timeout(const Duration(seconds: 8));
        if (response.statusCode != 200) {
          fullRoute.addAll(start > 0 ? chunk.skip(1) : chunk);
          continue;
        }

        final data = jsonDecode(response.body) as Map<String, dynamic>;
        if (data['code'] != 'Ok') {
          fullRoute.addAll(start > 0 ? chunk.skip(1) : chunk);
          continue;
        }

        final encoded = data['routes'][0]['geometry'] as String;
        final decoded = _decodePolyline(encoded);
        fullRoute.addAll(start > 0 ? decoded.skip(1) : decoded);
      } catch (_) {
        fullRoute.addAll(start > 0 ? chunk.skip(1) : chunk);
      }
    }

    return fullRoute.isEmpty ? points : fullRoute;
  }

  // Decode Google encoded polyline
  List<LatLng> _decodePolyline(String encoded) {
    final List<LatLng> result = [];
    int index = 0, lat = 0, lng = 0;
    while (index < encoded.length) {
      int shift = 0, result0 = 0;
      int b;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result0 |= (b & 0x1F) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dlat = (result0 & 1) != 0 ? ~(result0 >> 1) : result0 >> 1;
      lat += dlat;

      shift = 0;
      result0 = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result0 |= (b & 0x1F) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dlng = (result0 & 1) != 0 ? ~(result0 >> 1) : result0 >> 1;
      lng += dlng;

      result.add(LatLng(lat / 1e5, lng / 1e5));
    }
    return result;
  }

  void _buildHistoryView(List<Map<String, String>> points) async {
    final latLngs = points
        .map((e) => LatLng(double.parse(e['lat']!), double.parse(e['long']!)))
        .toList();

    // Build numbered markers dulu (urut dari 1 = titik pertama/terlama)
    final markers = <Marker>{};
    for (int i = 0; i < latLngs.length; i++) {
      // points[0] = paling baru (dari history service, insert di depan)
      // Jadi nomor 1 = points.last = yang paling lama / titik awal
      final displayNumber = latLngs.length - i;
      final isFirst = i == latLngs.length - 1;  // titik awal perjalanan
      final isLast = i == 0;                     // titik akhir / terbaru

      final icon = await _makeNumberedMarker(displayNumber, isFirst, isLast);

      markers.add(Marker(
        markerId: MarkerId('h_$i'),
        position: latLngs[i],
        icon: icon,
        infoWindow: InfoWindow(
          title: isLast
              ? '📍 Titik $displayNumber – Terbaru'
              : isFirst
                  ? '🟢 Titik $displayNumber – Awal Perjalanan'
                  : 'Titik $displayNumber',
          snippet:
              '${latLngs[i].latitude.toStringAsFixed(5)}, ${latLngs[i].longitude.toStringAsFixed(5)}',
        ),
        zIndex: isLast ? 2.0 : (isFirst ? 1.5 : 1.0),
      ));
    }

    // Untuk directions, urut dari terlama ke terbaru (kronologis)
    final chronological = List<LatLng>.from(latLngs.reversed);
    final routePoints = await _fetchDirectionsRoute(chronological);

    if (!mounted) return;

    setState(() {
      _historyMarkers = markers;
      _historyPolylines = {
        Polyline(
          polylineId: const PolylineId('history_route'),
          points: routePoints,
          width: 4,
          color: const Color(0xFFFF7BAC),
          patterns: [],
          jointType: JointType.round,
          endCap: Cap.roundCap,
          startCap: Cap.roundCap,
        ),
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    // Tidak ada lokasi sama sekali
    if (!_isLiveMode &&
        (widget.allPoints == null || widget.allPoints!.isEmpty)) {
      return _buildNoLocation();
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FC),
      body: SafeArea(
        child: Stack(
          children: [
          
            Positioned.fill(
              child: _buildMap(),
            ),

            // ── Top bar ─────────────────────────
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _buildTopBar(),
            ),

            
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: _isLiveMode ? _buildLiveCard() : _buildHistoryCard(),
            ),

            
            if (_isLiveMode)
              Positioned(
                bottom: 200,
                right: 20,
                child: _buildFollowFab(),
              ),
          ],
        ),
      ),
    );
  }

  
  Widget _buildMap() {
    LatLng initialTarget;
    if (_currentPos != null) {
      initialTarget = _currentPos!;
    } else if (widget.allPoints != null && widget.allPoints!.isNotEmpty) {
      initialTarget = LatLng(
        double.parse(widget.allPoints!.first['lat']!),
        double.parse(widget.allPoints!.first['long']!),
      );
    } else {
      initialTarget = const LatLng(-6.2, 106.8);
    }

    
    final Set<Marker> liveMarkers = _currentPos == null
        ? {}
        : {
            Marker(
              markerId: const MarkerId('tracker'),
              position: _currentPos!,
              icon: BitmapDescriptor.defaultMarkerWithHue(
                  BitmapDescriptor.hueRose),
              infoWindow: InfoWindow(
                title: '📍 Lokasi Anak',
                snippet: _lastUpdate != '-' ? 'Update: $_lastUpdate' : null,
              ),
              zIndex: 2,
            ),
          };

    // Trail polyline live
    final Set<Polyline> livePolylines = _trail.length >= 2
        ? {
            Polyline(
              polylineId: const PolylineId('live_trail'),
              points: List.from(_trail),
              width: 4,
              color: const Color(0xFFFF7BAC).withValues(alpha: 0.7),
              patterns: [],
            ),
          }
        : {};

    return GoogleMap(
      onMapCreated: (controller) {
        _mapController = controller;
      },
      initialCameraPosition: CameraPosition(
        target: initialTarget,
        zoom: 16.5,
      ),
      markers: _isLiveMode ? liveMarkers : _historyMarkers,
      polylines: _isLiveMode ? livePolylines : _historyPolylines,
      zoomControlsEnabled: false,
      myLocationButtonEnabled: false,
      compassEnabled: false,
      mapToolbarEnabled: false,
      onCameraMoveStarted: () {
        // User geser peta → matikan auto-follow
        if (_cameraFollowing) {
          setState(() => _cameraFollowing = false);
        }
      },
    );
  }


  Widget _buildTopBar() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          _CircleBtn(
            icon: Icons.arrow_back_ios_new_rounded,
            onTap: () => Navigator.pop(context),
          ),
          const SizedBox(width: 12),
          // Title chip
          Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.08),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isLiveMode) ...[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: _gpsFixed
                          ? const Color(0xFF4CAF50)
                          : Colors.orange,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                ],
                Text(
                  _isLiveMode ? 'Live Tracking' : 'Riwayat Jalur',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF2D2D2D),
                  ),
                ),
              ],
            ),
          ),
          const Spacer(),
          _CircleBtn(
            icon: _isLiveMode
                ? Icons.my_location_rounded
                : Icons.zoom_out_map_rounded,
            color: const Color(0xFFFF7BAC),
            onTap: _isLiveMode ? _centerOnTracker : _fitHistoryBounds,
          ),
        ],
      ),
    );
  }

  void _centerOnTracker() {
    if (_currentPos == null || _mapController == null) return;
    setState(() => _cameraFollowing = true);
    _mapController!.animateCamera(
      CameraUpdate.newCameraPosition(
        CameraPosition(target: _currentPos!, zoom: 16.5),
      ),
    );
  }

  void _fitHistoryBounds() {
    if (_mapController == null) return;
    if (widget.allPoints == null || widget.allPoints!.isEmpty) return;

    final lats = widget.allPoints!
        .map((e) => double.parse(e['lat']!))
        .toList();
    final lngs = widget.allPoints!
        .map((e) => double.parse(e['long']!))
        .toList();

    final sw =
        LatLng(lats.reduce(math.min), lngs.reduce(math.min));
    final ne =
        LatLng(lats.reduce(math.max), lngs.reduce(math.max));

    _mapController!.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(southwest: sw, northeast: ne),
        80,
      ),
    );
  }

  // ── FAB follow ───────────────────────────────
  Widget _buildFollowFab() {
    return GestureDetector(
      onTap: _centerOnTracker,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 46,
        height: 46,
        decoration: BoxDecoration(
          color: _cameraFollowing
              ? const Color(0xFFFF7BAC)
              : Colors.white,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Icon(
          Icons.navigation_rounded,
          color: _cameraFollowing
              ? Colors.white
              : const Color(0xFFFF7BAC),
          size: 22,
        ),
      ),
    );
  }


  Widget _buildLiveCard() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 20,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Status GPS
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _gpsFixed
                      ? const Color(0xFFE8F5E9)
                      : const Color(0xFFFFF3E0),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  _gpsFixed
                      ? Icons.gps_fixed_rounded
                      : Icons.gps_not_fixed_rounded,
                  color: _gpsFixed
                      ? const Color(0xFF4CAF50)
                      : Colors.orange,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isLoadingGps
                          ? 'Menunggu sinyal GPS...'
                          : _gpsFixed
                              ? 'GPS Terkunci'
                              : 'Sinyal GPS lemah',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _gpsFixed
                            ? const Color(0xFF2D2D2D)
                            : Colors.orange,
                      ),
                    ),
                    if (_currentPos != null)
                      Text(
                        '${_currentPos!.latitude.toStringAsFixed(5)}°, '
                        '${_currentPos!.longitude.toStringAsFixed(5)}°',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey[500],
                        ),
                      ),
                  ],
                ),
              ),
              if (_lastUpdate != '-')
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFE4EE),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _lastUpdate,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFFF4D88),
                    ),
                  ),
                ),
            ],
          ),

          if (_isLoadingGps) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(
              color: Color(0xFFFF7BAC),
              backgroundColor: Color(0xFFFFE4EE),
              borderRadius: BorderRadius.all(Radius.circular(4)),
            ),
          ],

          // Alamat
          if (_address != null && !_isLoadingAddress) ...[
            const SizedBox(height: 14),
            const Divider(height: 1, color: Color(0xFFF0F0F0)),
            const SizedBox(height: 14),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F4FD),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.home_work_rounded,
                    color: Color(0xFF4A90D9),
                    size: 18,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _address!,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFF2D2D2D),
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],

          if (_isLoadingAddress && _currentPos != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.5,
                    color: Color(0xFFFF7BAC),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Mencari alamat...',
                  style:
                      TextStyle(fontSize: 12, color: Colors.grey[400]),
                ),
              ],
            ),
          ],

          // Trail info
          if (_trail.length > 1) ...[
            const SizedBox(height: 12),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF0F5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.route_rounded,
                      size: 14, color: Color(0xFFFF7BAC)),
                  const SizedBox(width: 6),
                  Text(
                    '${_trail.length} titik jalur terekam',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFFF7BAC),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHistoryCard() {
    final count = widget.allPoints?.length ?? 0;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 20,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFFFE4EE),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(Icons.map_rounded,
                color: Color(0xFFFF7BAC), size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Riwayat Jalur',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF2D2D2D),
                  ),
                ),
                Text(
                  '$count titik lokasi • Ketuk marker untuk detail',
                  style:
                      TextStyle(fontSize: 12, color: Colors.grey[500]),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: _fitHistoryBounds,
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xFFFF7BAC),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                'Fit',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  
  Widget _buildNoLocation() {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F8FC),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.location_off_rounded,
                    size: 70, color: Color(0xFFFF7BAC)),
                const SizedBox(height: 20),
                const Text(
                  'Lokasi Belum Tersedia',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF2D2D2D),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Pastikan perangkat tracker sudah mengirim data GPS',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: Colors.grey[600]),
                ),
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF7BAC),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: const Text('Kembali'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}


class _CircleBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final Color? color;

  const _CircleBtn({required this.icon, required this.onTap, this.color});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 12,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Icon(icon,
            size: 18, color: color ?? const Color(0xFF2D2D2D)),
      ),
    );
  }
}