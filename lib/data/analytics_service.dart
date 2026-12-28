import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Google Analytics (Firebase Analytics).
///
/// iOS ayarı `ios/Runner/GoogleService-Info.plist`, Android ayarı
/// `android/app/google-services.json` dosyasından okunur. Dosya yoksa
/// (ör. Android akışı henüz eklenmediyse) başlatma sessizce atlanır ve
/// uygulama analitiksiz çalışmaya devam eder.
class AnalyticsService {
  AnalyticsService._();
  static final AnalyticsService instance = AnalyticsService._();

  FirebaseAnalytics? _analytics;

  bool get enabled => _analytics != null;

  Future<void> init() async {
    if (kIsWeb) return;
    try {
      await Firebase.initializeApp().timeout(const Duration(seconds: 5));
      _analytics = FirebaseAnalytics.instance;
    } catch (e) {
      debugPrint('Analytics başlatılamadı: $e');
    }
  }

  /// Adı verilmiş rotalar (`RouteSettings.name`) için ekran görüntüleme olayı.
  List<NavigatorObserver> get observers {
    final a = _analytics;
    return a == null ? const [] : [FirebaseAnalyticsObserver(analytics: a)];
  }
}
