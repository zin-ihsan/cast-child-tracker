import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  static const int _alertId = 1;
  static const int _sosId = 2;

  static Future<void> init() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');

    const settings = InitializationSettings(android: android);

    await _notifications.initialize(settings);

    final AndroidFlutterLocalNotificationsPlugin? androidImpl = _notifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();

    await androidImpl?.requestNotificationsPermission();

    await androidImpl?.createNotificationChannel(
      const AndroidNotificationChannel(
        'tracker_alert_channel',
        'Tracker Alerts',
        description: 'Notifikasi status tracker anak',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ),
    );
  }

  static const AndroidNotificationDetails _androidDetails =
      AndroidNotificationDetails(
        'tracker_alert_channel',
        'Tracker Alerts',
        channelDescription: 'Notifikasi status tracker anak',

        icon: '@mipmap/ic_launcher',

        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        onlyAlertOnce: false,
        autoCancel: true,
        visibility: NotificationVisibility.public,
      );

  static const NotificationDetails _details = NotificationDetails(
    android: _androidDetails,
  );

  static Future<void> showDangerNotification() async {
    await _notifications.show(
      _alertId,
      '⚠️ Anak di Luar Jangkauan',
      'Bluetooth terputus. Pelacakan GPS via GSM aktif.',
      _details,
    );
  }

  static Future<void> showSafeNotification() async {
    await _notifications.show(
      _alertId,
      '✅ Anak Kembali Aman',
      'Bluetooth tracker berhasil terhubung kembali.',
      _details,
    );
  }

  static Future<void> showSosNotification() async {
    await _notifications.show(
      _sosId,
      '🆘 SOS! Anak Butuh Bantuan',
      'Tombol SOS ditekan. Segera periksa lokasi anak!',
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'tracker_alert_channel',
          'Tracker Alerts',
          channelDescription: 'Notifikasi status tracker anak',
          icon: '@mipmap/ic_launcher',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          enableVibration: true,
          onlyAlertOnce: false,
          autoCancel: false,
          visibility: NotificationVisibility.public,
          fullScreenIntent: true,
        ),
      ),
    );
  }

  static Future<void> cancelAlertNotification() async {
    await _notifications.cancel(_alertId);
  }

  static Future<void> cancelAllNotifications() async {
    await _notifications.cancelAll();
  }
}