import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'app_secrets.dart';
import 'device_service.dart';
import 'location_service.dart';
import 'models.dart';
import 'place_flags.dart';

/// Sunucu kökü (göreli görsel yollarını tamamlamak için).
const String kApiHost = 'https://api.gezgah.com';

/// Gezgah REST API istemcisi — tek (singleton) Dio örneği.
/// FLUTTER_API_GUIDE.md + GUVENLIK.md yapılandırmasını izler.
///
/// Güvenlik interceptor'ı her isteğe (yapılandırıldıysa) şunları ekler:
///  - `X-App-Key` (AppSecrets.appKey)
///  - `Authorization: Bearer <cihaz token>` (güvenli depodan)
///  - HMAC imza başlıkları `X-Timestamp` / `X-Nonce` / `X-Signature`
class Api {
  Api._();
  static final Api instance = Api._();

  static const _storage = FlutterSecureStorage();
  static const _deviceTokenKey = 'device_token';
  static const _uyeTokenKey = 'uye_token';

  late final Dio dio = Dio(
    BaseOptions(
      baseUrl: '$kApiHost/rest',
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
      contentType: 'application/json',
      // 5xx altı durumlarda exception fırlatma; zarftaki success'e bakacağız.
      validateStatus: (status) => status != null && status < 500,
      headers: {'Accept': 'application/json'},
    ),
  )..interceptors.add(_SecurityInterceptor());

  // Güvenli depo (iOS Keychain / Android Keystore) bazı cihazlarda ilk
  // kurulumda ya da yeniden kurulumda hata verebiliyor (ör. iOS -25308
  // errSecInteractionNotAllowed, Android'de yedekten dönen ama anahtarı
  // kaybolmuş şifreli kayıt). Eskiden bu hata istek interceptor'ına kadar
  // çıkıyor ve TÜM API istekleri sonsuza kadar asılı kalıyordu (ilk açılışta
  // boş ana sayfa; kapatıp açınca düzeliyordu). Artık depo hataları yutulur ve
  // değer oturum boyunca bellekte tutulur.
  final Map<String, String?> _mem = {};

  // Depo bir kez hata/zaman aşımı verdiyse oturumun geri kalanında yalnız
  // bellek kullanılır (her istekte 3 sn beklenmesin).
  bool _storageBroken = false;

  Future<String?> _read(String key) async {
    if (_storageBroken) return _mem[key];
    try {
      // Süre sınırı: depo hiç yanıt vermezse de istekler beklemesin.
      final v = await _storage
          .read(key: key)
          .timeout(const Duration(seconds: 3));
      if (v != null && v.isNotEmpty) _mem[key] = v;
      return v ?? _mem[key];
    } catch (e) {
      debugPrint('Güvenli depo okunamadı ($key): $e');
      _storageBroken = true;
      return _mem[key];
    }
  }

  Future<void> _write(String key, String value) async {
    _mem[key] = value;
    if (_storageBroken) return;
    try {
      await _storage
          .write(key: key, value: value)
          .timeout(const Duration(seconds: 3));
    } catch (e) {
      debugPrint('Güvenli depoya yazılamadı ($key): $e');
      _storageBroken = true;
    }
  }

  Future<void> _delete(String key) async {
    _mem.remove(key);
    try {
      await _storage.delete(key: key);
    } catch (e) {
      debugPrint('Güvenli depodan silinemedi ($key): $e');
    }
  }

  // --- Cihaz token (güvenli depo) --------------------------------------------
  Future<String?> get deviceToken => _read(_deviceTokenKey);
  Future<void> saveDeviceToken(String t) => _write(_deviceTokenKey, t);
  Future<void> clearDeviceToken() => _delete(_deviceTokenKey);

  // --- Üye token'ı (güvenli depo) --------------------------------------------
  // `/uye/giris` yanıtından dönen `app_uyeler.token`. Her başarılı girişte
  // yenilenir (UYE_LOGIN.md). Yalnızca `/uye/me` ve `/uye/cikis` gibi üyeye
  // özel çağrılarda explicit gönderilir; genel Bearer olarak cihaz token'ı
  // kullanılmaya devam eder (bildirim/cihaz mantığını bozmamak için).
  Future<String?> get uyeToken => _read(_uyeTokenKey);
  Future<void> saveUyeToken(String t) => _write(_uyeTokenKey, t);
  Future<void> clearUyeToken() => _delete(_uyeTokenKey);
}

/// Girişte numara kayıtlı değil (`404 kayit_gerekli`) — kayıt akışına yönlendir.
class KayitGerekliException extends AuthException {
  KayitGerekliException([super.message = 'Bu numarayla kayıtlı hesap yok.']);
}

/// Kayıtta numara zaten kayıtlı (`409`) — giriş akışına yönlendir.
class GirisGerekliException extends AuthException {
  GirisGerekliException([
    super.message = 'Bu numara zaten kayıtlı. Giriş yapabilirsin.',
  ]);
}

/// Kod gönderilmedi / süresi doldu / 5 hatalı deneme (`need_code`) — yeni kod
/// istenmeli.
class KodGerekliException extends AuthException {
  KodGerekliException([
    super.message = 'Kodun süresi doldu. Yeni kod isteyebilirsin.',
  ]);
}

/// Girilen SMS kodu hatalı (`code_wrong`).
class KodHataliException extends AuthException {
  KodHataliException([super.message = 'Kod hatalı. Tekrar dene.']);
}

/// Kimlik doğrulama (giriş/kayıt) hataları için kullanıcıya gösterilebilir
/// mesaj taşıyan istisna.
class AuthException implements Exception {
  final String message;
  AuthException(this.message);
  @override
  String toString() => message;
}

/// Hız sınırı aşıldığında (HTTP 429) fırlatılır (rest-api-v2 §4). Kullanıcıya
/// "biraz sonra tekrar dene" mesajı göstermek ve kısa bir backoff uygulamak
/// için kullanılır. [retryAfter] sunucu `Retry-After` başlığını verirse dolar.
class RateLimitException implements Exception {
  final String message;
  final Duration? retryAfter;
  RateLimitException(this.message, {this.retryAfter});
  @override
  String toString() => message;
}

/// Rezervasyon akışı hataları (rezervasyon-api.md §3). [detail] sunucunun
/// döndüğü `error.details` kodudur (ör. `need_code`, `code_wrong`,
/// `need_consent`, `closed`, `need_bolge`) — UI buna göre tepki verebilir.
class ReservationException implements Exception {
  final String message;
  final String? detail;
  ReservationException(this.message, {this.detail});
  @override
  String toString() => message;
}

/// Kedy asistanı hataları (app-kedy.md). Kullanıcıya gösterilebilir mesaj taşır.
class KedyException implements Exception {
  final String message;
  KedyException(this.message);
  @override
  String toString() => message;
}

/// Gezgah Plus gerektiren bir uca Plus'sız (veya giriş yapmadan) erişilince
/// fırlatılır (UYELIK_PLUS.md §7, HTTP 403 `plus_gerekli`). [girisGerekli]
/// true ise üye girişi de yapılmamıştır → UI önce girişe, sonra paywall'a
/// yönlendirebilir.
class PlusRequiredException implements Exception {
  final String message;
  final bool girisGerekli;
  PlusRequiredException(this.message, {this.girisGerekli = false});
  @override
  String toString() => message;
}

/// Gezgah Plus satın alma / doğrulama hataları (UYELIK_PLUS.md §4). [detail]
/// sunucunun döndüğü hata kodu; 402 makbuz doğrulanamadı, 401 üye değil.
class PlusException implements Exception {
  final String message;
  final String? detail;
  PlusException(this.message, {this.detail});
  @override
  String toString() => message;
}

/// Her isteğe güvenlik başlıklarını ekler (bkz. GUVENLIK.md §4).
class _SecurityInterceptor extends Interceptor {
  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    try {
      await _prepare(options);
    } catch (e) {
      // Son güvence: hiçbir hata isteği asılı bırakmasın.
      debugPrint('İstek hazırlanırken hata (${options.path}): $e');
    }
    handler.next(options);
  }

  Future<void> _prepare(RequestOptions options) async {
    // 1) Uygulama anahtarı (yapılandırıldıysa).
    if (AppSecrets.hasAppKey) {
      options.headers['X-App-Key'] = AppSecrets.appKey;
    }

    // 2) Cihaz token'ı → Bearer.
    //    Çağıran Authorization'ı açıkça verdiyse (ör. `/uye/cikis` veya
    //    `/uye/me` üye token'ıyla) ona dokunma. Aksi halde cihaz token'ını kullan:
    //    Kayıt endpoint'i (`/cihaz/kayit`) token gerektirmez; ayrıca token'ın
    //    üretildiği yer olduğu için burada kaydı beklemek özyinelemeye yol
    //    açar → muaf tut. Diğer tüm isteklerde cihaz kaydı tamamlanana kadar
    //    bekle ki istekler token hazır olmadan gidip 401'e düşmesin. Bu,
    //    ana sayfanın açılışta boş gelmesine neden olan yarış durumunu
    //    (race condition) ortadan kaldırır (bkz. GUVENLIK.md §4).
    if (!options.headers.containsKey('Authorization')) {
      // `ensureRegistered()` kaydı bekletir VE nihai (sunucu onaylı) token'ı
      // döndürür. Bu değeri doğrudan kullanıyoruz; depodan yeniden okumuyoruz.
      // Böylece register() token'ı henüz depoya yazarken interceptor'ın eski
      // değeri okuması (yarış durumu) imkânsız hale gelir (bkz. GUVENLIK.md §4).
      //
      // Dio bu async metodu BEKLEMEDEN çağırır: burada fırlayan bir hata
      // `handler.next`'in hiç çağrılmamasına ve isteğin sonsuza kadar asılı
      // kalmasına yol açar (zaman aşımı da işlemez, istek gönderilmemiştir).
      // Bu yüzden token adımı hata yakalanarak ve süre sınırıyla yapılır;
      // ne olursa olsun istek aşağıda serbest bırakılır.
      String? token;
      try {
        if (!_isDeviceRegisterPath(options.path)) {
          token = await DeviceService.instance.ensureRegistered().timeout(
            const Duration(seconds: 12),
          );
        } else {
          token = await Api.instance.deviceToken;
        }
      } catch (e) {
        debugPrint('Cihaz token hazırlanamadı, istek tokensız gidiyor: $e');
        token = await Api.instance.deviceToken; // bellekteki değer (hatasız)
      }
      if (token != null && token.isNotEmpty) {
        options.headers['Authorization'] = 'Bearer $token';
        // Bu isteğin cihaz token'ıyla yetkilendirildiğini işaretle; 401
        // otomatik yenileme yalnızca bu isteklerde çalışır (üye token'lı
        // `/uye/me` gibi çağrılar hariç).
        options.extra['__device_auth__'] = true;
      }
    }

    // 3) HMAC istek imzası (signing_secret yapılandırıldıysa).
    if (AppSecrets.hasSigning) {
      final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      final nonce = _nonce();
      final path = _normalizePath(options.path);
      final bodyStr = options.data == null
          ? ''
          : (options.data is String
                ? options.data as String
                : jsonEncode(options.data));
      final bodyHash = sha256.convert(utf8.encode(bodyStr)).toString();
      final base =
          '${options.method.toUpperCase()}\n$path\n$ts\n$nonce\n$bodyHash';
      final sig = Hmac(
        sha256,
        utf8.encode(AppSecrets.signingSecret),
      ).convert(utf8.encode(base)).toString();
      options.headers['X-Timestamp'] = ts;
      options.headers['X-Nonce'] = nonce;
      options.headers['X-Signature'] = sig;
    }
  }

  /// Yanıt token geçersizliği (401) gösteriyorsa: cihaz token'ını temizle,
  /// yeniden kaydol ve isteği **bir kez** tekrarla. Cihazda eski/bayat bir
  /// token kalmışsa (ör. sunucu DB'si sıfırlandıysa) ana sayfa sessizce boş
  /// kalmak yerine kendi kendini onarır (bkz. GUVENLIK.md §4.2).
  @override
  Future<void> onResponse(
    Response response,
    ResponseInterceptorHandler handler,
  ) async {
    // Hız sınırı (rest-api-v2 §4): 429'u hata olarak yükselt ki çağıranlar
    // (özellikle `_guard`'lı kimlik akışları) kullanıcıya net mesaj + backoff
    // gösterebilsin. `validateStatus < 500` olduğundan buraya normal yanıt
    // olarak düşer; burada reddediyoruz.
    if (response.statusCode == 429) {
      return handler.reject(
        DioException(
          requestOptions: response.requestOptions,
          response: response,
          type: DioExceptionType.badResponse,
          error: RateLimitException(
            _rateLimitMessage(response),
            retryAfter: _retryAfter(response),
          ),
        ),
      );
    }

    final opts = response.requestOptions;
    final alreadyRetried = opts.extra['__auth_retried__'] == true;
    final usedDeviceAuth = opts.extra['__device_auth__'] == true;
    if (_isAuthFailure(response) &&
        usedDeviceAuth &&
        !_isDeviceRegisterPath(opts.path) &&
        !alreadyRetried) {
      try {
        final token = await DeviceService.instance.forceReregister().timeout(
          const Duration(seconds: 12),
        );
        opts.extra['__auth_retried__'] = true;
        if (token.isNotEmpty) {
          opts.headers['Authorization'] = 'Bearer $token';
        }
        final retried = await Api.instance.dio.fetch(opts);
        return handler.resolve(retried);
      } catch (_) {
        // Yeniden kayıt/tekrar başarısızsa orijinal yanıtı geçir.
      }
    }
    handler.next(response);
  }

  /// Yanıt "geçerli token gerekli" (401 / success:false) durumunu gösteriyor mu?
  bool _isAuthFailure(Response response) {
    if (response.statusCode == 401) return true;
    final data = response.data;
    if (data is Map && data['success'] == false) {
      final msg = (data['error'] is Map ? data['error']['message'] : null);
      if (msg is String && msg.toLowerCase().contains('token')) return true;
    }
    return false;
  }

  /// 429 yanıtından sunucunun döndüğü mesajı çıkarır; yoksa genel mesaj.
  String _rateLimitMessage(Response response) {
    final data = response.data;
    if (data is Map && data['error'] is Map) {
      final m = data['error']['message'];
      if (m is String && m.trim().isNotEmpty) return m;
    }
    return 'Çok fazla istek gönderildi. Lütfen biraz sonra tekrar dene.';
  }

  /// `Retry-After` başlığını (saniye) süreye çevirir; yoksa null.
  Duration? _retryAfter(Response response) {
    final h = response.headers.value('retry-after');
    final secs = h == null ? null : int.tryParse(h.trim());
    return secs == null ? null : Duration(seconds: secs);
  }

  /// `/cihaz/kayit` cihaz token'ının üretildiği yerdir; token hazırlığını
  /// burada beklemek özyinelemeye (deadlock) yol açar → bu yol muaftır.
  bool _isDeviceRegisterPath(String path) => path.contains('/cihaz/kayit');

  /// Sorgu parametrelerini ve sondaki `/`'ı atarak imza tabanındaki PATH'i verir.
  String _normalizePath(String p) {
    var path = p;
    final q = path.indexOf('?');
    if (q >= 0) path = path.substring(0, q);
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  String _nonce() {
    final r = Random.secure();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

/// Üye giriş/çıkış/profil — `/uye/*` (UYE_LOGIN.md).
///
/// **Parolasızdır:** `/uye/giris` e-posta'ya göre upsert yapar; kayıt varsa
/// login (200), yoksa oluşturur (201). Her başarılı girişte yeni bir üye
/// token'ı döner ve saklanır. Genel Bearer olarak cihaz token'ı kullanılmaya
/// devam eder; isteğe `device_token` eklenerek cihaz üye ile ilişkilendirilir.
class UyeRepository {
  UyeRepository._();
  static final UyeRepository instance = UyeRepository._();

  Dio get _dio => Api.instance.dio;

  /// `POST /uye/kayit` — parolalı yeni hesap. Zorunlu: isim, soyisim, email,
  /// telefon, parola (≥6). E-posta zaten kayıtlıysa 409 → [AuthException].
  /// Cihaz token'ı Bearer olarak interceptor'dan eklenir; `device_token`
  /// body'ye de eklenerek cihaz üye ile ilişkilendirilir.
  /// `POST /uye/kayit-kod-gonder` — kayıt öncesi telefona 6 haneli SMS kodu
  /// (UYELIK_PLUS.md §2.1). Başarıda kod geçerlilik süresini (sn) döner.
  /// 409 (telefon kayıtlı) / 429 / 503 durumlarında [AuthException].
  Future<int> kayitKodGonder({
    required String ulkeKodu,
    required String telefon,
  }) async {
    try {
      final res = await _dio.post(
        '/uye/kayit-kod-gonder',
        data: {'ulke_kodu': ulkeKodu, 'telefon': telefon.trim()},
      );
      final body = res.data;
      if (body is Map && body['success'] == true) {
        final meta = (body['meta'] as Map?) ?? const {};
        return (meta['gecerlilik_sn'] as num?)?.toInt() ?? 300;
      }
      throw AuthException(
        _errorMessage(body) ?? 'Doğrulama kodu gönderilemedi.',
      );
    } on DioException catch (e) {
      // 409: numara zaten kayıtlı → giriş akışına yönlendirilmeli.
      if (e.response?.statusCode == 409) {
        throw GirisGerekliException(
          _errorMessage(e.response?.data) ??
              'Bu numara zaten kayıtlı. Giriş yapabilirsin.',
        );
      }
      throw _girisHatasi(e, fallback: 'Doğrulama kodu gönderilemedi.');
    }
  }

  /// `POST /uye/kayit` — SMS OTP'li yeni hesap. Zorunlu: isim, soyisim, email,
  /// telefon, **kod** (SMS). Parola opsiyoneldir; gönderilmezse hesap yalnız
  /// SMS ile çalışır (UYE_GIRIS_SMS.md). E-posta/telefon kayıtlıysa 409.
  Future<AppUser> kayit({
    required String isim,
    required String soyisim,
    required String email,
    required String telefon,
    required String kod,
    String? parola,
    String ulkeKodu = '+90',
    String? cinsiyet,
    String? dogumGunu,
    int? ilceId,
  }) async {
    final device = await Api.instance.deviceToken;
    final res = await _guard(
      () => _dio.post(
        '/uye/kayit',
        data: {
          'isim': isim.trim(),
          'soyisim': soyisim.trim(),
          'email': email.trim(),
          'telefon': telefon.trim(),
          if (parola != null && parola.isNotEmpty) 'parola': parola,
          'kod': kod.trim(),
          'ulke_kodu': ulkeKodu,
          if (cinsiyet != null && cinsiyet.isNotEmpty) 'cinsiyet': cinsiyet,
          if (dogumGunu != null && dogumGunu.isNotEmpty)
            'dogum_gunu': dogumGunu,
          'ilce_id': ?ilceId,
          if (device != null && device.isNotEmpty) 'device_token': device,
        },
      ),
    );
    return _handleUye(res, fallback: 'Kayıt yapılamadı. Bilgileri kontrol et.');
  }

  /// `POST /uye/giris-kod-gonder` — parolasız giriş 1. adım (UYE_GIRIS_SMS.md).
  /// Telefona 6 haneli SMS kodu gönderir. Dönen `gecerlilikSn` (varsayılan 300)
  /// geri sayım için, `ad` "Merhaba X" gösterimi için kullanılır.
  ///
  /// Numara kayıtlı değilse [KayitGerekliException] (404 `kayit_gerekli`),
  /// 60 sn/saatlik sınırda [RateLimitException], diğer hatalarda
  /// [AuthException] fırlatır.
  Future<({int gecerlilikSn, String? ad, bool sms})> girisKodGonder({
    required String ulkeKodu,
    required String telefon,
  }) async {
    try {
      final res = await _dio.post(
        '/uye/giris-kod-gonder',
        data: {'ulke_kodu': ulkeKodu, 'telefon': telefon.trim()},
      );
      final body = res.data;
      if (body is Map && body['success'] == true) {
        final data = (body['data'] as Map?) ?? const {};
        final meta = (body['meta'] as Map?) ?? const {};
        final ad = meta['ad'];
        return (
          gecerlilikSn: (meta['gecerlilik_sn'] as num?)?.toInt() ?? 300,
          ad: (ad is String && ad.trim().isNotEmpty) ? ad.trim() : null,
          sms: data['sms'] == true,
        );
      }
      throw AuthException(
        _errorMessage(body) ?? 'Doğrulama kodu gönderilemedi.',
      );
    } on DioException catch (e) {
      throw _girisHatasi(e, fallback: 'Doğrulama kodu gönderilemedi.');
    }
  }

  /// `POST /uye/giris` — parolasız giriş 2. adım: telefon + SMS kodu.
  /// Kod hatalıysa [KodHataliException], süresi dolduysa/hak bittiyse
  /// [KodGerekliException] fırlatır (UYE_GIRIS_SMS.md).
  Future<AppUser> girisKodIle({
    required String ulkeKodu,
    required String telefon,
    required String kod,
  }) async {
    final device = await Api.instance.deviceToken;
    try {
      final res = await _dio.post(
        '/uye/giris',
        data: {
          'ulke_kodu': ulkeKodu,
          'telefon': telefon.trim(),
          'kod': kod.trim(),
          if (device != null && device.isNotEmpty) 'device_token': device,
        },
      );
      return _handleUye(
        res,
        fallback: 'Giriş yapılamadı. Bilgileri kontrol et.',
      );
    } on DioException catch (e) {
      throw _girisHatasi(e, fallback: 'Giriş yapılamadı.');
    }
  }

  /// Giriş uçlarındaki hata gövdesini (`kayit_gerekli`, `need_code`,
  /// `code_wrong`) uygun istisnaya çevirir.
  Exception _girisHatasi(DioException e, {required String fallback}) {
    final err = e.error;
    if (err is RateLimitException) return err;
    final body = e.response?.data;
    final status = e.response?.statusCode;
    final msg = _errorMessage(body);

    // İşaretler gövdenin kökünde, `error` ya da `error.details` içinde olabilir.
    bool flag(String key) {
      if (body is! Map) return false;
      if (body[key] == true) return true;
      final er = body['error'];
      if (er is Map) {
        if (er[key] == true) return true;
        final d = er['details'];
        if (d is Map && d[key] == true) return true;
      }
      final d = body['details'];
      if (d is Map && d[key] == true) return true;
      return false;
    }

    if (flag('kayit_gerekli') || status == 404) {
      return KayitGerekliException(
        msg ?? 'Bu numarayla kayıtlı hesap yok. Hemen kayıt olabilirsin.',
      );
    }
    if (flag('code_wrong')) return KodHataliException(msg ?? 'Kod hatalı.');
    if (flag('need_code')) {
      return KodGerekliException(
        msg ?? 'Kodun süresi doldu. Yeni kod isteyebilirsin.',
      );
    }
    if (status == 429) return RateLimitException(msg ?? _dioMessage(e));
    return AuthException(msg ?? _dioMessage(e));
  }

  /// `GET /ilceler` — üye formundaki ilçe seçimi ve liste ekranlarındaki
  /// bölge filtresi (hepsi İstanbul). Başarılı yanıt oturum boyunca bellekte
  /// tutulur (liste sabit). Hata/boşsa boş liste döner.
  Future<List<Ilce>> ilceler() async {
    final cached = _ilceCache;
    if (cached != null) return cached;
    final list = await _fetchIlceler();
    if (list.isNotEmpty) _ilceCache = list;
    return list;
  }

  List<Ilce>? _ilceCache;

  Future<List<Ilce>> _fetchIlceler() async {
    try {
      final res = await _dio.get('/ilceler');
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      final list = data
          .whereType<Map<String, dynamic>>()
          .map(Ilce.fromJson)
          .where((i) => i.id > 0 && i.ad.isNotEmpty)
          .toList();
      list.sort((a, b) => trCompare(a.ad, b.ad));
      return list;
    } catch (_) {
      return const [];
    }
  }

  /// `POST /uye/cikis` — üye token'ını sunucuda geçersiz kılar (varsa), sonra
  /// yerel üye token'ını temizler. Ağ hatasında da yerel temizlik yapılır.
  Future<void> cikis() async {
    final token = await Api.instance.uyeToken;
    try {
      await _dio.post(
        '/uye/cikis',
        options: (token != null && token.isNotEmpty)
            ? Options(headers: {'Authorization': 'Bearer $token'})
            : null,
      );
    } catch (_) {
      // Sunucuya ulaşılamasa da yerel oturum kapatılacak.
    }
    await Api.instance.clearUyeToken();
  }

  /// `GET /uye/me` — üye token'ına göre güncel profil. Token yoksa/geçersizse
  /// (401) `null` döner (oturum sessizce doğrulanabilir).
  Future<AppUser?> me() async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) return null;
    try {
      final res = await _dio.get(
        '/uye/me',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      final uye = data is Map ? data['uye'] : null;
      return uye is Map<String, dynamic> ? AppUser.fromJson(uye) : null;
    } catch (_) {
      return null;
    }
  }

  /// `POST /uye/guncelle` — giriş yapmış üyenin profilini günceller (kısmi).
  /// Form tüm alanları yönettiği için hepsi gönderilir; boş `cinsiyet`/
  /// `dogum_gunu`/`ilce_id` sunucuda ilgili alanı temizler (null). E-posta
  /// başka hesapta ise 409 → [AuthException]. Token değişmez.
  Future<AppUser> guncelle({
    required String isim,
    required String soyisim,
    required String email,
    required String telefon,
    String? ulkeKodu,
    String? cinsiyet,
    String? dogumGunu,
    int? ilceId,
  }) async {
    final token = await Api.instance.uyeToken;
    final res = await _guard(
      () => _dio.post(
        '/uye/guncelle',
        data: {
          'isim': isim.trim(),
          'soyisim': soyisim.trim(),
          'email': email.trim(),
          'telefon': telefon.trim(),
          if (ulkeKodu != null && ulkeKodu.isNotEmpty) 'ulke_kodu': ulkeKodu,
          // Boş gönderim → sunucu ilgili alanı temizler (null yapar).
          'cinsiyet': cinsiyet ?? '',
          'dogum_gunu': dogumGunu ?? '',
          'ilce_id': ilceId,
        },
        options: (token != null && token.isNotEmpty)
            ? Options(headers: {'Authorization': 'Bearer $token'})
            : null,
      ),
    );
    final body = res.data;
    if (body is! Map || body['success'] != true) {
      throw AuthException(_errorMessage(body) ?? 'Profil güncellenemedi.');
    }
    final data = body['data'];
    final uye = data is Map ? data['uye'] : null;
    if (uye is! Map<String, dynamic>) {
      throw AuthException('Profil güncellenemedi.');
    }
    return AppUser.fromJson(uye);
  }

  /// `POST /uye/avatar` — Plus üyesinin avatarını yükler (UYELIK_PLUS.md §5).
  /// [base64] çıplak base64 veya `data:image/...;base64,...` olabilir; sunucu
  /// 512×512 merkez-kare JPEG'e dönüştürür. Yeni avatar tam URL'ini döner.
  /// Plus yoksa 403 → [PlusRequiredException]; diğer hatalarda [AuthException].
  Future<String> avatarYukle(String base64) async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) {
      throw PlusRequiredException(
        'Bu özellik için giriş yapmalısın.',
        girisGerekli: true,
      );
    }
    try {
      final res = await _dio.post(
        '/uye/avatar',
        data: {'avatar': base64},
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = res.data;
      if (res.statusCode == 403 || _detail(body) == 'plus_gerekli') {
        throw PlusRequiredException(
          _errorMessage(body) ?? 'Bu özellik Gezgah Plus üyeliği gerektirir.',
        );
      }
      if (body is! Map || body['success'] != true) {
        throw AuthException(_errorMessage(body) ?? 'Avatar yüklenemedi.');
      }
      final data = body['data'];
      final url = data is Map ? (data['avatar'] as String?) : null;
      return url ?? '';
    } on PlusRequiredException {
      rethrow;
    } on AuthException {
      rethrow;
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) {
        throw PlusRequiredException(
          _errorMessage(e.response?.data) ??
              'Bu özellik Gezgah Plus üyeliği gerektirir.',
        );
      }
      throw AuthException(_dioMessage(e));
    }
  }

  /// `DELETE /uye/avatar` — avatarı kaldırır (Plus şartı yok). Hatalıysa
  /// [AuthException].
  Future<void> avatarSil() async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) return;
    final res = await _guard(
      () => _dio.delete(
        '/uye/avatar',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      ),
    );
    final body = res.data;
    if (body is! Map || body['success'] != true) {
      throw AuthException(_errorMessage(body) ?? 'Avatar kaldırılamadı.');
    }
  }

  /// Yanıt zarfındaki `error.details` kodunu (varsa) döndürür.
  String? _detail(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final d = err['details'];
    if (d is String && d.trim().isNotEmpty) return d;
    if (d is Map && d['code'] is String) return d['code'] as String;
    return null;
  }

  /// Yanıttan üye + token çıkarır; token'ı saklar, [AppUser] döner.
  Future<AppUser> _handleUye(Response res, {required String fallback}) async {
    final body = res.data;
    if (body is! Map || body['success'] != true) {
      throw AuthException(_errorMessage(body) ?? fallback);
    }
    final data = body['data'];
    if (data is! Map) throw AuthException(fallback);
    final token = data['token'] as String?;
    if (token != null && token.isNotEmpty) {
      await Api.instance.saveUyeToken(token);
    }
    final uye = data['uye'];
    if (uye is! Map<String, dynamic>) throw AuthException(fallback);
    return AppUser.fromJson(uye);
  }

  /// Yanıt zarfındaki `error.message`'ı (varsa) döndürür.
  String? _errorMessage(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final msg = err['message'];
    return (msg is String && msg.trim().isNotEmpty) ? msg : null;
  }

  /// Ağ/beklenmedik hataları kullanıcıya gösterilebilir [AuthException]'a çevirir.
  Future<Response> _guard(Future<Response> Function() run) async {
    try {
      return await run();
    } on AuthException {
      rethrow;
    } on RateLimitException {
      rethrow;
    } on DioException catch (e) {
      // Hız sınırı (429): RateLimitException olarak yükselt ki UI backoff
      // (geri sayım) uygulayabilsin (rest-api-v2 §4).
      final err = e.error;
      if (err is RateLimitException) throw err;
      if (e.response?.statusCode == 429) {
        throw RateLimitException(_dioMessage(e));
      }
      throw AuthException(_dioMessage(e));
    } catch (_) {
      throw AuthException('Beklenmeyen bir hata oluştu. Lütfen tekrar dene.');
    }
  }

  String _dioMessage(DioException e) {
    // Hız sınırı (429): interceptor RateLimitException taşır → net mesaj göster.
    final err = e.error;
    if (err is RateLimitException) return err.message;
    if (e.response?.statusCode == 429) {
      return 'Çok fazla deneme yapıldı. Lütfen biraz sonra tekrar dene.';
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Bağlantı zaman aşımına uğradı. İnternetini kontrol et.';
      case DioExceptionType.connectionError:
        return 'Sunucuya bağlanılamadı. İnternetini kontrol et.';
      default:
        return 'Bağlantı hatası. Lütfen tekrar dene.';
    }
  }
}

/// Yasal metinler / sözleşmeler — `/sozlesmeler` (SOZLESMELER.md).
/// Üye girişi gerekmez, cihaz token'ı yeterlidir. Liste ve gövde kısa süreli
/// bellekte tutulur (sunucuda ayrıca 15 dk Redis önbelleği vardır).
class SozlesmeRepository {
  SozlesmeRepository._();
  static final SozlesmeRepository instance = SozlesmeRepository._();

  Dio get _dio => Api.instance.dio;

  static const _ttl = Duration(minutes: 15);
  List<Sozlesme>? _listCache;
  DateTime? _listAt;
  final Map<String, Sozlesme> _bodyCache = {};

  /// Güncel metin seti (yeni-sozlesmeler.txt, 16.12.2026): eski 6 metin 2
  /// zorunlu + 2 isteğe bağlı metne indirildi. Sunucu henüz eski seti
  /// dönüyorsa (birleşik `aydinlatma-metni` yoksa) bu liste kullanılır ve
  /// gövdeler uygulamaya gömülü metinlerden ([kLegalTexts]) gösterilir.
  /// Slug ve sürümler backend'e verilenlerle aynı (SOZLESMELER_V2.md); sunucu
  /// güncellenince onaylar yeniden sorulmaz.
  static const List<Sozlesme> guncelSet = [
    Sozlesme(
      slug: 'kullanici-sozlesmesi',
      baslik: 'Kullanıcı Sözleşmesi',
      surum: 'kullanici-v2',
      tip: 'zorunlu',
      ozet: 'Hizmetin kapsamı, üyelik, rezervasyon, kampanya ve Gezgah Plus '
          'koşulları.',
      yururlukTarihi: '2026-12-16',
    ),
    Sozlesme(
      slug: 'aydinlatma-metni',
      baslik: 'Gizlilik ve Kişisel Veriler Aydınlatma Metni',
      surum: 'aydinlatma-v2',
      tip: 'zorunlu',
      ozet: 'Hangi verilerin neden işlendiği, çerezler ve hakların.',
      yururlukTarihi: '2026-12-16',
    ),
    Sozlesme(
      slug: 'acik-riza-beyanlari',
      baslik: 'Açık Rıza Beyanları',
      surum: 'acikriza-v2',
      tip: 'opsiyonel',
      ozet: 'Konum ve kişiselleştirilmiş öneri için isteğe bağlı rızalar.',
      yururlukTarihi: '2026-12-16',
    ),
    Sozlesme(
      slug: 'ticari-ileti-izni',
      baslik: 'Ticari Elektronik İleti İzni',
      surum: 'ileti-v1',
      tip: 'opsiyonel',
      ozet: 'Kampanya ve tanıtım iletileri için isteğe bağlı izin.',
      yururlukTarihi: '2026-12-16',
    ),
  ];

  /// Sunucudaki liste yeni sete geçti mi (birleşik aydınlatma metni var mı)?
  bool? _sunucuGuncel;

  static List<Sozlesme> _gomulu(String? tip) =>
      tip == null ? guncelSet : guncelSet.where((s) => s.tip == tip).toList();

  /// `GET /sozlesmeler` — hafif liste (gövde dönmez), `sira`'ya göre sıralı.
  /// [tip] `zorunlu` | `opsiyonel` (verilmezse hepsi). Sunucu eski seti
  /// dönüyorsa, hata verirse ya da boşsa güncel gömülü set ([guncelSet]).
  Future<List<Sozlesme>> liste({String? tip}) async {
    final fresh = _listAt != null && DateTime.now().difference(_listAt!) < _ttl;
    if (_listCache != null && fresh) {
      return tip == null
          ? _listCache!
          : _listCache!.where((s) => s.tip == tip).toList();
    }
    try {
      final res = await _dio.get('/sozlesmeler');
      final body = res.data;
      if (body is! Map || body['success'] != true) return _gomulu(tip);
      final data = body['data'];
      if (data is! List) return _gomulu(tip);
      final list = data
          .whereType<Map<String, dynamic>>()
          .map(Sozlesme.fromJson)
          .where((s) => s.slug.isNotEmpty)
          .toList();
      _sunucuGuncel = list.any((s) => s.slug == 'aydinlatma-metni');
      final kullan = _sunucuGuncel! ? list : guncelSet;
      _listCache = kullan;
      _listAt = DateTime.now();
      return tip == null ? kullan : kullan.where((s) => s.tip == tip).toList();
    } catch (_) {
      return _gomulu(tip);
    }
  }

  /// `GET /sozlesmeler/{slug}` — tam gövde. Bulunamazsa/hata olursa `null`.
  /// Sunucu henüz eski metin setindeyse `null` döner: çağıran gömülü güncel
  /// metni gösterir (aynı slug sunucuda eski sürümü taşıyor olabilir).
  Future<Sozlesme?> metin(String slug) async {
    if (slug.isEmpty) return null;
    if (_sunucuGuncel == null) await liste();
    if (_sunucuGuncel != true) return null;
    final cached = _bodyCache[slug];
    if (cached != null) return cached;
    try {
      final res = await _dio.get('/sozlesmeler/$slug');
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      if (data is! Map<String, dynamic>) return null;
      final s = Sozlesme.fromJson(data);
      if (s.slug.isEmpty) return null;
      _bodyCache[slug] = s;
      return s;
    } catch (_) {
      return null;
    }
  }
}

/// Mekan (öne çıkan firma) verisi için repository.
class PlacesRepository {
  PlacesRepository._();
  static final PlacesRepository instance = PlacesRepository._();

  // Vitrin verisi sık değişmez → kısa süreli bellek cache (~12 dk).
  List<Place>? _featuredCache;
  DateTime? _featuredAt;
  static const _ttl = Duration(minutes: 12);

  /// Öne çıkan mekanları getirir (anasayfa "Popüler Mekanlar" vitrini).
  /// `GET /one-cikan-firmalar`
  Future<List<Place>> oneCikanFirmalar({
    String? type, // 'restoran' | 'plaj' | 'mesire' | null (hepsi)
    int page = 1,
    int limit = 20,
    bool forceRefresh = false,
  }) async {
    final fresh =
        _featuredAt != null && DateTime.now().difference(_featuredAt!) < _ttl;
    if (!forceRefresh && _featuredCache != null && fresh) {
      return _featuredCache!;
    }

    final res = await Api.instance.dio.get(
      '/one-cikan-firmalar',
      queryParameters: {'type': ?type, 'page': page, 'limit': limit},
    );

    final body = res.data as Map<String, dynamic>;
    if (body['success'] != true) {
      throw Exception(body['error']?['message'] ?? 'Öne çıkanlar alınamadı');
    }

    final list = (body['data'] as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(_fromFeatured)
        .toList();

    _featuredCache = list;
    _featuredAt = DateTime.now();
    return list;
  }

  /// API kaydını uygulamadaki Place modeline dönüştürür.
  Place _fromFeatured(Map<String, dynamic> json) {
    final typeLabel = switch (json['type']) {
      'restoran' => 'Restoran',
      'plaj' => 'Plaj',
      'mesire' => 'Mesire',
      _ => 'Mekan',
    };

    // thumbnail göreli yol olabilir; yoksa boş bırak (NetImage placeholder gösterir).
    final thumb = json['thumbnail'];
    String image = '';
    if (thumb is String && thumb.isNotEmpty) {
      image = thumb.startsWith('http') ? thumb : '$kApiHost$thumb';
    }

    final coord = _parseCoord(json['kordinat']);

    return Place(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? json['name'] as String
          : 'İsimsiz Mekan',
      category: typeLabel,
      subtitle: typeLabel,
      rating: 0, // API vitrin yanıtında puan yok → kartta gizlenir
      distance: '',
      price: '',
      image: image,
      lat: coord?.$1 ?? 41.0082,
      lng: coord?.$2 ?? 28.9784,
      tags: [json['type'] as String? ?? ''],
    );
  }

  /// "enlem, boylam" metnini (lat, lng) ikilisine çevirir.
  (double, double)? _parseCoord(dynamic raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    final parts = raw.split(',');
    if (parts.length != 2) return null;
    final lat = double.tryParse(parts[0].trim());
    final lng = double.tryParse(parts[1].trim());
    if (lat == null || lng == null) return null;
    return (lat, lng);
  }
}

/// Bir mekan (`yzd_posts` restoran) API kaydını temsil eden ara model.
/// Koordinatı geçerli değilse [lat]/[lng] null kalır (mesafe hesaplanamaz).
class ApiPlace {
  final int id;
  final String name;
  final String image;
  final double? lat;
  final double? lng;
  final String sehir; // il
  final String ilce; // ilçe
  final bool verified; // ERP doğrulama (dogrulanmis) — mavi tik
  final List<int> categoryIds;

  /// Mekanda aktif filtre id'leri (`filtre_ids`) ve özellik id'leri
  /// (`ozellik_ids`) — istemci tarafı süzme için (FILTRELER_TIP_BAZLI.md).
  final List<int> filterIds;
  final List<int> ozellikIds;

  /// API'den gelen işletmeye özel harita ikonu anahtarı (`custom_ikon`).
  /// Doluysa haritada bu ikon (app içindeki setten) gösterilir; boşsa kategori
  /// ikonuna düşülür.
  final String customIcon;

  /// Gezgah Plus işletme mi (`is_plus`). Haritada turuncu pinle gösterilir.
  /// Alan gelmezse false (HARITA_PLUS_IKON.md).
  final bool isPlus;

  // Önceden üretilmiş thumbnail'ler (thumbnail-update.md). Yoksa null.
  final String? thumbnail;
  final String? thumbSquare;
  final String? thumbCard;
  final String? thumbWide;

  /// Sunucunun tahmini yol mesafesi (metre). Yalnız konumlu isteklerde gelir
  /// (`/mekanlar/yakindakiler`, `/arama`); diske cache'lenmez (MESAFE-MOBIL.md).
  final int? mesafeM;

  /// Gün → çalışma saati (`calisma_saatleri`). Liste uçları gönderirse dolu
  /// (ACIK_KAPALI_LISTE.md); bugün göndermiyor → boş.
  final Map<String, String> calismaSaatleri;

  /// Eklenme tarihi (`date`, "YYYY-MM-DD"). "Eklenme tarihine göre" sıralama
  /// için; gelmezse boş.
  final String date;

  /// İlçe id'si (`bolge`; `/ilceler` id'leriyle aynı). Bölge filtresi için.
  final int? bolgeId;

  /// Aktif kampanyanın en yüksek indirimi (%) — `kampanya` özeti
  /// (KAMPANYA_LISTE_ROZET.md). Yoksa null.
  final int? kampanyaIndirim;

  const ApiPlace({
    required this.id,
    required this.name,
    required this.image,
    this.lat,
    this.lng,
    this.sehir = '',
    this.ilce = '',
    this.verified = false,
    this.categoryIds = const [],
    this.filterIds = const [],
    this.ozellikIds = const [],
    this.customIcon = '',
    this.isPlus = false,
    this.thumbnail,
    this.thumbSquare,
    this.thumbCard,
    this.thumbWide,
    this.mesafeM,
    this.calismaSaatleri = const {},
    this.date = '',
    this.bolgeId,
    this.kampanyaIndirim,
  });

  /// Ekran alanına göre en uygun görsel: istenen boyut → `thumbnail` → `image`.
  String thumb(ThumbSize size) {
    final t = switch (size) {
      ThumbSize.square => thumbSquare,
      ThumbSize.card => thumbCard,
      ThumbSize.wide => thumbWide,
    };
    if (t != null && t.isNotEmpty) return t;
    if (thumbnail != null && thumbnail!.isNotEmpty) return thumbnail!;
    return image;
  }

  bool get hasCoord => lat != null && lng != null;

  /// "İl · İlçe" metni (yalnızca biri varsa onu, ikisi de yoksa boş döner).
  String get cityDistrict {
    final parts = [sehir, ilce].where((s) => s.trim().isNotEmpty).toList();
    return parts.join(' · ');
  }

  /// Uygulamadaki [Place] kartına dönüştürür.
  Place toPlace({String subtitle = '', String distance = ''}) => Place(
    id: id,
    name: name,
    category: 'Restoran',
    subtitle: subtitle,
    rating: 0,
    distance: distance,
    price: '',
    image: image,
    lat: lat ?? 41.0082,
    lng: lng ?? 28.9784,
    tags: const ['restoran'],
    verified: verified,
    filterIds: filterIds,
    ozellikIds: ozellikIds,
    kampanyaIndirim: kampanyaIndirim,
    thumbnail: thumbnail,
    thumbSquare: thumbSquare,
    thumbCard: thumbCard,
    thumbWide: thumbWide,
  );

  /// Yerel önbellek (disk) için serileştirme.
  Map<String, dynamic> toCacheJson() => {
    'id': id,
    'name': name,
    'image': image,
    'lat': lat,
    'lng': lng,
    'sehir': sehir,
    'ilce': ilce,
    'dogrulanmis': verified,
    'category_ids': categoryIds,
    'custom_ikon': customIcon,
    'is_plus': isPlus,
  };

  factory ApiPlace.fromCache(Map<String, dynamic> j) => ApiPlace(
    id: (j['id'] as num?)?.toInt() ?? 0,
    name: (j['name'] as String?) ?? '',
    image: (j['image'] as String?) ?? '',
    lat: (j['lat'] as num?)?.toDouble(),
    lng: (j['lng'] as num?)?.toDouble(),
    sehir: (j['sehir'] as String?) ?? '',
    ilce: (j['ilce'] as String?) ?? '',
    verified: j['dogrulanmis'] == true,
    categoryIds:
        (j['category_ids'] as List?)?.map((e) => (e as num).toInt()).toList() ??
        const [],
    customIcon: (j['custom_ikon'] as String?) ?? '',
    isPlus: parsePlusFlag(j),
  );
}

/// Ana sayfa sponsorlu (ERP "Ana Sayfa Popüler") kaydı: mekan + reklam
/// bitişi. [bitis] yoksa (eski kayıt) süresiz sayılır.
class PopulerMekan {
  final ApiPlace place;
  final DateTime? bitis;
  const PopulerMekan(this.place, {this.bitis});

  /// Reklam süresi dolmadı mı (cache'ten gösterirken kontrol edilir).
  bool get aktif => bitis == null || bitis!.isAfter(DateTime.now());

  Map<String, dynamic> toCacheJson() => {
    ...place.toCacheJson(),
    if (bitis != null) 'reklam_bitis': bitis!.toUtc().toIso8601String(),
  };

  factory PopulerMekan.fromCache(Map<String, dynamic> j) => PopulerMekan(
    ApiPlace.fromCache(j),
    bitis: DateTime.tryParse('${j['reklam_bitis'] ?? ''}'),
  );
}

/// Çoklu sıralama (ARAMA_COKLU_SIRALAMA.md): öncelik sırası KORUNARAK virgüllü
/// (`distance,likes`). Yalnız 2+ kriter seçiliyse gönderilir; tek kriterde
/// mevcut `sort=` yeterli olduğu için '' döner.
String siralarCsv(List<String>? s) {
  if (s == null) return '';
  final list = s.where((e) => e.trim().isNotEmpty).toList();
  return list.length < 2 ? '' : list.join(',');
}

/// Türkçe alfabe sırasıyla karşılaştırma (a b c ç d … ö p … ş t u ü …).
/// Düz `compareTo` Ç/Ö/Ş/Ü/İ ile başlayanları listenin sonuna atıyordu
/// (ör. "Çatalca", "Şile", "Üsküdar" en altta).
int trCompare(String a, String b) {
  const order = 'aâbcçdefgğhıiîjklmnoöprsştuüûvyz';
  int rank(int ch) {
    final i = order.indexOf(String.fromCharCode(ch));
    return i < 0 ? 1000 + ch : i;
  }

  String low(String s) =>
      s.replaceAll('I', 'ı').replaceAll('İ', 'i').toLowerCase();
  final x = low(a).runes.toList();
  final y = low(b).runes.toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final c = rank(x[i]).compareTo(rank(y[i]));
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

/// Id listesini API'nin beklediği biçime çevirir: sıralı, virgüllü
/// (`3,12,40`). Boş/null → '' (parametre hiç gönderilmez).
String idsCsv(Iterable<int>? ids) {
  if (ids == null || ids.isEmpty) return '';
  return (ids.toList()..sort()).join(',');
}

/// Arama sonucu: mekan bilgisi + eşleşme ayrıntıları (ARAMA.md).
class SearchResult {
  final ApiPlace place;
  final List<String> matchedProducts; // eslesen_urunler
  final List<String> matchTypes; // eslesme: "isim" | "menu" | "ozellik"
  final List<String> matchedOzellikler; // eslesen_ozellikler (ad listesi)
  final int? mesafeM; // konum verildiyse sunucudan gelen mesafe (metre)

  const SearchResult({
    required this.place,
    this.matchedProducts = const [],
    this.matchTypes = const [],
    this.matchedOzellikler = const [],
    this.mesafeM,
  });

  bool get matchedByMenu => matchTypes.contains('menu');
  bool get matchedByOzellik =>
      matchTypes.contains('ozellik') || matchedOzellikler.isNotEmpty;
}

/// Kategori detay/listeleme yanıtı (KATEGORI_LISTELEME.md).
class CategoryDetail {
  final Category category;
  final List<Category> subCategories; // alt_kategoriler
  final Place? pinned; // sabit_restoran
  final List<Place> places; // mekanlar (sayfalı)
  final int page;
  final int pages;
  final int total;
  final bool hasMore; // sonraki sayfa var mı
  final int? nextPage; // sonraki sayfa numarası (yoksa null)

  const CategoryDetail({
    required this.category,
    this.subCategories = const [],
    this.pinned,
    this.places = const [],
    this.page = 1,
    this.pages = 1,
    this.total = 0,
    this.hasMore = false,
    this.nextPage,
  });
}

/// Ana sayfa alanlarını besleyen repository.
/// Kategoriler, sponsorlu restoranlar, yakındakiler ve yeni eklenenler
/// (bkz. HOME_PAGE_SETTINGS.md). Yayınlanmamış özel endpoint'lerde `/mekanlar`
/// listesine zarifçe düşer.
class HomeRepository {
  HomeRepository._();
  static final HomeRepository instance = HomeRepository._();

  List<Category>? _categoriesCache;
  DateTime? _categoriesAt;
  static const _ttl = Duration(minutes: 12);

  // Kategori ağacı (/kategoriler/agac) kısa süreli cache'i.
  List<Category>? _agacCache;
  DateTime? _agacAt;

  // Arama yanıtı kısa süreli bellek cache'i (tab + sorgu + sayfa bazlı). Aynı/
  // önek sorgular ağ turu olmadan anında döner (sunucu Redis'ine ek).
  final Map<
    String,
    ({
      DateTime at,
      List<SearchResult> items,
      bool hasMore,
      int? nextPage,
      int total,
    })
  >
  _mekanCache = {};
  final Map<
    String,
    ({
      DateTime at,
      List<FoodResult> items,
      bool hasMore,
      int? nextPage,
      int total,
    })
  >
  _yemekCache = {};
  static const Duration _searchTtl = Duration(seconds: 90);
  static const int _searchCacheMax = 40;

  Dio get _dio => Api.instance.dio;

  /// Öne çıkan kategoriler (kısa süreli cache). Önce
  /// `GET /home-page-settings/one_cikan_kategoriler` denenir (kategoriler
  /// `icon` SVG'siyle birlikte, seçili sırada gelir); yayında değilse
  /// `GET /kategoriler`'e düşer.
  Future<List<Category>> kategoriler({bool forceRefresh = false}) async {
    final fresh =
        _categoriesAt != null &&
        DateTime.now().difference(_categoriesAt!) < _ttl;
    if (!forceRefresh && _categoriesCache != null && fresh) {
      return _categoriesCache!;
    }
    List<Category>? list = await _oneCikanKategoriler();
    list ??= await _tumKategoriler();
    _categoriesCache = list;
    _categoriesAt = DateTime.now();
    return list;
  }

  /// Mekan tipinde fiilen kullanılan kategoriler (`GET /kategoriler/tip/{type}`,
  /// KATEGORI_TIP_BAZLI.md). `mekan_sayisi` azalan sıralı gelir. Otopark, plaj
  /// ve mesire için dolu döner (tip liste ekranında alt sekme olarak
  /// kullanılır); kategorisi olmayan tiplerde (ör. müze) boş liste.
  Future<List<Category>> kategorilerTip(String type) async {
    if (type.isEmpty) return const [];
    final cached = _tipCache[type];
    final at = _tipAt[type];
    if (cached != null && at != null && DateTime.now().difference(at) < _ttl) {
      return cached;
    }
    try {
      final res = await _dio.get('/kategoriler/tip/$type');
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      final list = data
          .whereType<Map<String, dynamic>>()
          .map(Category.fromJson)
          .where((c) => c.id > 0)
          .toList();
      _tipCache[type] = list;
      _tipAt[type] = DateTime.now();
      return list;
    } catch (_) {
      return const [];
    }
  }

  final Map<String, List<Category>> _tipCache = {};
  final Map<String, DateTime> _tipAt = {};

  /// Tüm kategoriler + parent ilişkileri (`GET /kategoriler/agac`,
  /// yeni-endpoints.md). Her kayıtta `icon` (SVG) ve `mekan_sayisi` bulunur.
  /// Kısa süreli cache'lidir (sunucuda ayrıca Redis).
  Future<List<Category>> kategorilerAgac({bool forceRefresh = false}) async {
    final fresh = _agacAt != null && DateTime.now().difference(_agacAt!) < _ttl;
    if (!forceRefresh && _agacCache != null && fresh) return _agacCache!;
    try {
      final res = await _dio.get('/kategoriler/agac');
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      final list = data
          .whereType<Map<String, dynamic>>()
          .map(Category.fromJson)
          .where((c) => c.id > 0)
          .toList();
      _agacCache = list;
      _agacAt = DateTime.now();
      return list;
    } catch (_) {
      return const [];
    }
  }

  /// Kayan yazı şeridi (`GET /kayan-yazilar`, KAYAN_YAZI.md). ERP'deki
  /// "Reklam Ayarları → Kayan Yazı" metinleri, panelde belirlenen sırayla.
  /// Uç yayında değil / metin girilmemişse boş liste döner → şerit gizlenir.
  Future<List<String>> kayanYazilar() async {
    try {
      final res = await _dio.get('/kayan-yazilar');
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      return data
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Yalnızca öne çıkan kategoriler — `/kategoriler` yedeğine **düşmez**.
  /// Ana sayfa kategori vitrini bunu kullanır (yalnız kürateli liste gösterilir).
  /// Uç yayında değil/boşsa boş liste döner → bölüm gizlenir.
  Future<List<Category>> oneCikanKategoriler() async =>
      await _oneCikanKategoriler() ?? const [];

  /// `GET /home-page-settings/one_cikan_kategoriler` → `data.settings.categories`
  /// (id, name, slug, icon). Hata/boşsa `null` döner (çağıran yedeğe düşer).
  Future<List<Category>?> _oneCikanKategoriler() async {
    try {
      final res = await _dio.get('/home-page-settings/one_cikan_kategoriler');
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final settings = (body['data'] as Map?)?['settings'];
      final cats = (settings as Map?)?['categories'];
      if (cats is! List) return null;
      final list = cats
          .whereType<Map<String, dynamic>>()
          .map(Category.fromJson)
          .where((c) => c.id > 0)
          .toList();
      // sort_order'a göre artan sırala (KATEGORI_SIRALAMA.md); sort_order'ı
      // olmayanlar mevcut (dizi) sırasını koruyarak sona eklenir.
      final indexed = list.asMap().entries.toList();
      indexed.sort((a, b) {
        final sa = a.value.sortOrder;
        final sb = b.value.sortOrder;
        if (sa == null && sb == null) return a.key.compareTo(b.key);
        if (sa == null) return 1;
        if (sb == null) return -1;
        final c = sa.compareTo(sb);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
      final sorted = indexed.map((e) => e.value).toList();
      return sorted.isEmpty ? null : sorted;
    } catch (_) {
      return null;
    }
  }

  /// `GET /kategoriler` — tüm sistem kategorileri (yedek).
  Future<List<Category>> _tumKategoriler() async {
    final res = await _dio.get('/kategoriler');
    final body = res.data as Map<String, dynamic>;
    if (body['success'] != true) {
      throw Exception(body['error']?['message'] ?? 'Kategoriler alınamadı');
    }
    return (body['data'] as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(Category.fromJson)
        .toList();
  }

  /// Kategori detayı: kategori + alt kategoriler + sabit restoran + mekanlar.
  /// Önce tam detay `GET /kategoriler/{id}` denenir; yayında değilse
  /// `GET /kategoriler/{id}/mekanlar` (yalnızca mekan listesi) kullanılır.
  ///
  /// [filtreler] / [ozellikler] (AND) ve [bolge] (ilçe id) verilirse süzme
  /// SUNUCUDA yapılır; `meta.total` / `pages` süzülmüş kümeye aittir
  /// (LISTE_BOLGE_FILTRE.md, canlıda doğrulandı).
  Future<CategoryDetail> kategoriDetay(
    int id, {
    int page = 1,
    int limit = 20,
    List<int>? filtreler,
    List<int>? ozellikler,
    int? bolge,
    bool acik = false,
  }) async {
    final q = _kategoriFiltreQuery(filtreler, ozellikler, bolge, acik: acik);
    // 1) Tam detay endpoint'i (alt kategoriler + sabit restoran dahil).
    try {
      final res = await _dio.get(
        '/kategoriler/$id',
        queryParameters: {'page': page, 'limit': limit, ...q, ..._locQuery()},
      );
      final body = res.data as Map<String, dynamic>;
      if (body['success'] == true && body['data'] is Map<String, dynamic>) {
        return _parseCategoryDetail(body, page);
      }
    } catch (_) {
      // detay endpoint'i yok → mekan listesine düş
    }
    // 2) Yedek: sadece kategori mekanları.
    return _kategoriMekanlar(id, page: page, limit: limit, query: q);
  }

  /// Kategori uçları için filtre sorgusu (boş olanlar gönderilmez).
  Map<String, dynamic> _kategoriFiltreQuery(
    List<int>? filtreler,
    List<int>? ozellikler,
    int? bolge, {
    bool acik = false,
  }) {
    final fq = idsCsv(filtreler);
    final oq = idsCsv(ozellikler);
    return {
      if (fq.isNotEmpty) 'filtreler': fq,
      if (oq.isNotEmpty) 'ozellikler': oq,
      if (bolge != null && bolge > 0) 'bolge': bolge,
      // "Şu an açık olanlar" (ACIK_SIMDI_FILTRE.md). Sunucu bugün yok
      // sayıyor; ekran yüklenen kayıtları çalışma saatlerine göre de süzer.
      if (acik) 'acik': 1,
    };
  }

  CategoryDetail _parseCategoryDetail(Map<String, dynamic> body, int page) {
    final data = body['data'] as Map<String, dynamic>;

    final kat = data['kategori'] is Map<String, dynamic>
        ? Category.fromJson(data['kategori'] as Map<String, dynamic>)
        : const Category(id: 0, name: 'Kategori');

    final subs =
        (data['alt_kategoriler'] as List<dynamic>?)
            ?.whereType<Map<String, dynamic>>()
            .map(Category.fromJson)
            .toList() ??
        const <Category>[];

    final pinnedJson = data['sabit_restoran'];
    final pinned = pinnedJson is Map<String, dynamic>
        ? _restToPlace(pinnedJson, sponsored: true)
        : null;

    final places =
        (data['mekanlar'] as List<dynamic>?)
            ?.whereType<Map<String, dynamic>>()
            .map((e) => _restToPlace(e))
            .toList() ??
        const <Place>[];

    final meta = (body['meta'] as Map<String, dynamic>?) ?? const {};
    final curPage = (meta['page'] as num?)?.toInt() ?? page;
    final pages = (meta['pages'] as num?)?.toInt() ?? 1;
    final hasMore = meta['has_more'] as bool? ?? (curPage < pages);
    return CategoryDetail(
      category: kat,
      subCategories: subs,
      pinned: pinned,
      places: places,
      page: curPage,
      pages: pages,
      total: (meta['total'] as num?)?.toInt() ?? places.length,
      hasMore: hasMore,
      nextPage:
          (meta['next_page'] as num?)?.toInt() ??
          (hasMore ? curPage + 1 : null),
    );
  }

  /// `GET /kategoriler/{id}/mekanlar` — kategori mekanlarının düz sayfalı
  /// listesi (kategori adı `meta.kategori`'den gelir).
  Future<CategoryDetail> _kategoriMekanlar(
    int id, {
    int page = 1,
    int limit = 20,
    Map<String, dynamic> query = const {},
  }) async {
    final res = await _dio.get(
      '/kategoriler/$id/mekanlar',
      queryParameters: {'page': page, 'limit': limit, ...query, ..._locQuery()},
    );
    final body = res.data as Map<String, dynamic>;
    if (body['success'] != true) {
      throw Exception(body['error']?['message'] ?? 'Kategori bulunamadı');
    }
    final places =
        (body['data'] as List<dynamic>?)
            ?.whereType<Map<String, dynamic>>()
            .map((e) => _restToPlace(e))
            .toList() ??
        const <Place>[];
    final meta = (body['meta'] as Map<String, dynamic>?) ?? const {};
    final name = (meta['kategori'] as String?)?.trim() ?? '';
    final curPage = (meta['page'] as num?)?.toInt() ?? page;
    final pages = (meta['pages'] as num?)?.toInt() ?? 1;
    final hasMore = meta['has_more'] as bool? ?? (curPage < pages);
    return CategoryDetail(
      category: Category(id: id, name: name.isNotEmpty ? name : 'Kategori'),
      places: places,
      page: curPage,
      pages: pages,
      total: (meta['total'] as num?)?.toInt() ?? places.length,
      hasMore: hasMore,
      nextPage:
          (meta['next_page'] as num?)?.toInt() ??
          (hasMore ? curPage + 1 : null),
    );
  }

  /// Kategori/arama restoran kaydını liste kartı [Place]'ine çevirir.
  /// Koordinat yoksa lat/lng NaN kalır (mesafe hesaplanamaz). `distance`
  /// alanına "İl · İlçe" yazılır (kart alt satırındaki konum ikonu için).
  Place _restToPlace(Map<String, dynamic> j, {bool sponsored = false}) {
    final ap = _parsePlace(j);
    return Place(
      id: ap.id,
      name: ap.name,
      category: 'Restoran',
      subtitle: 'Restoran',
      rating: 0,
      distance: ap.cityDistrict,
      price: '',
      image: ap.image,
      lat: ap.lat ?? double.nan,
      lng: ap.lng ?? double.nan,
      tags: const ['restoran'],
      verified: j['dogrulanmis'] == true,
      sponsored: sponsored,
      date: (j['date'] as String?) ?? '',
      filterIds:
          (j['filtre_ids'] as List<dynamic>?)
              ?.whereType<num>()
              .map((e) => e.toInt())
              .toList() ??
          const [],
      ozellikIds:
          (j['ozellik_ids'] as List<dynamic>?)
              ?.whereType<num>()
              .map((e) => e.toInt())
              .toList() ??
          const [],
      mesafeM: ap.mesafeM,
      bolgeId: ap.bolgeId,
      calismaSaatleri: ap.calismaSaatleri,

      kampanyaIndirim: ap.kampanyaIndirim,
      thumbnail: ap.thumbnail,
      thumbSquare: ap.thumbSquare,
      thumbCard: ap.thumbCard,
      thumbWide: ap.thumbWide,
    );
  }

  /// Harita mekanları (HARITA.md). `GET /harita?kategori=&type=`.
  /// Yalnızca koordinatı olanlar döner (sayfalama yok).
  Future<List<ApiPlace>> harita({int? kategori, String? type}) async {
    try {
      final res = await _dio.get(
        '/harita',
        // Konum: sunucu `mesafe_m` eklerse harita kartı onu gösterir.
        queryParameters: {'kategori': ?kategori, 'type': ?type, ..._locQuery()},
      );
      final body = res.data as Map<String, dynamic>;
      if (body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      return data
          .whereType<Map<String, dynamic>>()
          .map(_parsePlace)
          .where((p) => p.hasCoord)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Filtre + özellik listesi (KATEGORI_OZELLIK_FILTRE.md). `GET /filtreler?type=`.
  /// `data` = filtreler (type'a göre), `meta.ozellikler` = özellikler (tipsiz).
  Future<({List<Filter> filtreler, List<Filter> ozellikler})> filtreler({
    String? type,
  }) async {
    try {
      final res = await _dio.get(
        '/filtreler',
        queryParameters: {'type': ?type},
      );
      final body = res.data as Map<String, dynamic>;
      if (body['success'] != true) {
        return (filtreler: const <Filter>[], ozellikler: const <Filter>[]);
      }
      final data = body['data'];
      final filtreler = data is List
          ? data.whereType<Map<String, dynamic>>().map(Filter.fromJson).toList()
          : <Filter>[];
      final meta = body['meta'];
      final ozData = meta is Map<String, dynamic> ? meta['ozellikler'] : null;
      final ozellikler = ozData is List
          ? ozData
                .whereType<Map<String, dynamic>>()
                .map(Filter.fromJson)
                .toList()
          : <Filter>[];
      return (filtreler: filtreler, ozellikler: ozellikler);
    } catch (_) {
      return (filtreler: const <Filter>[], ozellikler: const <Filter>[]);
    }
  }

  /// Özellik id → SVG ikon. Detay yanıtındaki `ozellikler[]` ikon taşımıyor;
  /// ikonlar `/filtreler` → `meta.ozellikler`'de (tipsiz liste) geliyor
  /// (OLANAK_IKONLARI.md). Başarılı sonuç oturum boyunca bellekte tutulur.
  Future<Map<int, String>> ozellikIkonlari() async {
    final cached = _ozellikIkonCache;
    if (cached != null) return cached;
    final r = await filtreler(type: 'restoran');
    final map = <int, String>{
      for (final o in r.ozellikler)
        if (o.icon != null && o.icon!.trim().isNotEmpty) o.id: o.icon!,
    };
    if (map.isNotEmpty) _ozellikIkonCache = map;
    return map;
  }

  Map<int, String>? _ozellikIkonCache;

  /// Üst düzey (parent == 0) kategori id'leri. `/kategoriler` yalnızca üst
  /// düzey kategorileri döndürdüğü için bu küme, "parent 0" evrenini temsil
  /// eder. Hata durumunda boş küme döner (çağıran tarafta tümü gösterilir).
  Future<Set<int>> ustDuzeyKategoriIdleri() async {
    try {
      final all = await kategoriler();
      return {
        for (final c in all)
          if (c.isTopLevel) c.id,
      };
    } catch (_) {
      return const {};
    }
  }

  /// Üst düzey (parent == 0) kategoriler id → kategori (ikon dahil), TÜM
  /// tipler için (restoran, mesire, plaj…). Mekan detayındaki `kategoriler[]`
  /// ikon ve parent taşımadığı için ikon + "üst düzey mi" bilgisi buradan
  /// alınır.
  ///
  /// Kaynak `/kategoriler/agac` (tüm tiplerin kökleri). Eskiden yalnız
  /// ana sayfanın öne çıkan 8 restoran kategorisi kullanılıyordu; bu yüzden
  /// mesire/plaj kategorileri (ör. "Mesire & Piknik Alanı") süzülüp detayda
  /// kategori yerine tip ("Mesire") yazıyordu. Öne çıkan liste yedek olarak
  /// eklenir. Hata → boş (çağıran tüm kategorileri gösterir).
  Future<Map<int, Category>> ustDuzeyKategoriler() async {
    final out = <int, Category>{};
    try {
      for (final c in await kategorilerAgac()) {
        if (c.isTopLevel) out[c.id] = c;
      }
    } catch (_) {}
    try {
      for (final c in await kategoriler()) {
        if (c.isTopLevel) out.putIfAbsent(c.id, () => c);
      }
    } catch (_) {}
    return out;
  }

  /// Verilen id'lere ait kategorileri, [ids] sırasını koruyarak döner.
  Future<List<Category>> kategorilerByIds(List<int> ids) async {
    final all = await kategoriler();
    final byId = {for (final c in all) c.id: c};
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  /// `GET /mekanlar/{id}` — tek mekan detayı → [ApiPlace] (özet alanlar).
  Future<ApiPlace?> mekan(int id) async {
    try {
      final res = await _dio.get('/mekanlar/$id');
      final body = res.data as Map<String, dynamic>;
      if (body['success'] != true) return null;
      final data = body['data'];
      if (data is! Map<String, dynamic>) return null;
      return _parsePlace(data);
    } catch (_) {
      return null;
    }
  }

  /// `GET /mekanlar/{id}` — tam detay (MEKAN_DETAY.md): adres, çalışma
  /// saatleri, özellikler, galeri ve QR menüsü dahil. Hata/404'te `null`.
  /// (Not: bu çağrı sunucuda `tiklama` sayacını +1 arttırır.)
  ///
  /// [lat]/[lng] (gerçek cihaz konumu) verilirse yanıtta tahmini yol mesafesi
  /// `mesafe_m`/`mesafe_km` gelir (MESAFE-MOBIL.md §1).
  Future<PlaceDetail?> mekanDetay(int id, {double? lat, double? lng}) async {
    if (id <= 0) return null;
    try {
      final res = await _dio.get(
        '/mekanlar/$id',
        queryParameters: {
          if (lat != null && lng != null) 'lat': lat,
          if (lat != null && lng != null) 'lng': lng,
        },
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      if (data is! Map<String, dynamic>) return null;
      return PlaceDetail.fromJson(data, host: kApiHost);
    } catch (_) {
      return null;
    }
  }

  /// `POST /mekanlar/{id}/degerlendirme` — mekana 1–5 puan + opsiyonel yorum
  /// (MEKAN_DEGERLENDIRME.md). Üyenin tek değerlendirmesi olur (upsert). Başarıda
  /// güncel özet (ortalama + sayı) döner. Giriş yoksa/hatada [AuthException].
  Future<({double ortalama, int sayi})> degerlendirmeGonder(
    int postId, {
    required int puan,
    String? yorum,
  }) async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) {
      throw AuthException('Değerlendirme için giriş yapmalısın.');
    }
    try {
      final res = await _dio.post(
        '/mekanlar/$postId/degerlendirme',
        data: {
          'puan': puan,
          if (yorum != null && yorum.trim().isNotEmpty) 'yorum': yorum.trim(),
        },
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) {
        String? msg;
        final err = body is Map ? body['error'] : null;
        if (err is Map && err['message'] is String) {
          msg = err['message'] as String;
        }
        throw AuthException(msg ?? 'Değerlendirme gönderilemedi.');
      }
      final data = body['data'];
      final ozet = data is Map ? data['ozet'] : null;
      return (
        ortalama:
            (ozet is Map ? (ozet['ortalama'] as num?)?.toDouble() : null) ?? 0,
        sayi: (ozet is Map ? (ozet['sayi'] as num?)?.toInt() : null) ?? 0,
      );
    } on AuthException {
      rethrow;
    } on DioException {
      throw AuthException('Sunucuya ulaşılamadı. Lütfen tekrar dene.');
    }
  }

  /// Ana sayfa sponsorlu mekanları — ERP "Reklam → Ana Sayfa Popüler"
  /// (`GET /reklam/ana-sayfa-populer`, ANA_SAYFA_POPULER_API.md). Sunucu
  /// süresi dolan / yayında olmayan mekanları zaten eler; sıra `sira`.
  /// Bilinen gerçek konum varsa gönderilir (`mesafe_m`).
  ///
  /// Başarılı yanıtta liste döner (BOŞ olabilir → bölüm gizlenir); ağ /
  /// sunucu hatasında `null` (çağıran cache'e düşer).
  Future<List<PopulerMekan>?> anaSayfaPopuler() async {
    try {
      final res = await _dio.get(
        '/reklam/ana-sayfa-populer',
        queryParameters: _locQuery(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      return _reklamSatirlari(body['data']);
    } catch (_) {
      return null;
    }
  }

  /// `/reklam/*` mekan alanlarının ortak `data[]` ayrıştırması
  /// (REKLAM_ALANLARI_MOBIL.md): her satır `{sira, sure, mekan}`. `sira`ya
  /// göre dizilir, aynı mekan bir kez alınır. Süresi geçmiş satır atlanır
  /// (sunucu zaten göndermiyor).
  List<PopulerMekan> _reklamSatirlari(dynamic data) {
    if (data is! List) return const [];
    final rows = data.whereType<Map<String, dynamic>>().toList()
      ..sort(
        (a, b) => ((a['sira'] as num?) ?? 1 << 30).compareTo(
          (b['sira'] as num?) ?? 1 << 30,
        ),
      );
    final seen = <int>{};
    final out = <PopulerMekan>[];
    for (final r in rows) {
      final m = r['mekan'];
      if (m is! Map<String, dynamic>) continue;
      final p = _parsePlace(m);
      if (p.id <= 0 || !seen.add(p.id)) continue;
      final sure = r['sure'];
      final kayit = PopulerMekan(
        p,
        bitis: sure is Map ? DateTime.tryParse('${sure['bitis'] ?? ''}') : null,
      );
      if (kayit.aktif) out.add(kayit);
    }
    return out;
  }

  /// ERP Reklam mekan alanı. Başarılı yanıtta liste (BOŞ olabilir → alan
  /// gizlenir); ağ/sunucu hatasında `null`. Sunucu `no-store` gönderiyor:
  /// sonuç saklanmaz, ekran her açılışta yeniden ister. Bilinen gerçek konum
  /// varsa gönderilir (`mesafe_m`).
  Future<List<ApiPlace>?> _reklamMekanlar(
    String path, [
    Map<String, dynamic> query = const {},
  ]) async {
    try {
      final res = await _dio.get(
        path,
        queryParameters: {...query, ..._locQuery()},
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      return _reklamSatirlari(body['data']).map((r) => r.place).toList();
    } catch (_) {
      return null;
    }
  }

  /// ERP "Arama Sayfası Mekanları" — arama sayfası boşken "Öne çıkanlar".
  Future<List<ApiPlace>?> reklamAramaMekanlar() =>
      _reklamMekanlar('/reklam/arama-mekanlar');

  /// ERP "Arama Kutusu Önerileri" — arama kutusunun altındaki öneri satırları.
  Future<List<ApiPlace>?> reklamAramaOnerileri() =>
      _reklamMekanlar('/reklam/arama-onerileri');

  /// ERP "Kategori Sabitleme" — [kategoriId] listesinin en üstüne sabitlenen
  /// mekanlar. (`/kategoriler/{id}` → `sabit_restoran` ayrı bir kaynaktır.)
  /// Liste kartı [Place]'i olarak (çalışma saati + mesafe dahil), sponsorlu
  /// kart görünümüyle döner.
  Future<List<Place>?> reklamKategoriSabit(int kategoriId) async {
    final r = await _reklamMekanlar('/reklam/kategori-sabit', {
      'kategori_id': kategoriId,
    });
    return r?.map((p) => _apiToPlace(p, sponsored: true)).toList();
  }

  /// ERP "Öne Çıkan Etkinlikler" (`/reklam/etkinlikler`). Sunucu pasif ve
  /// tarihi geçmiş etkinlikleri göndermez. Başarılı yanıtta liste (boş
  /// olabilir → bölüm gizlenir); hatada `null`.
  Future<List<FeaturedEvent>?> reklamEtkinlikler() async {
    try {
      final res = await _dio.get('/reklam/etkinlikler');
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      if (data is! List) return const [];
      final rows = data.whereType<Map<String, dynamic>>().toList()
        ..sort(
          (a, b) => ((a['sira'] as num?) ?? 1 << 30).compareTo(
            (b['sira'] as num?) ?? 1 << 30,
          ),
        );
      final seen = <int>{};
      final out = <FeaturedEvent>[];
      for (final r in rows) {
        final e = r['etkinlik'];
        if (e is! Map<String, dynamic>) continue;
        final id = (e['id'] as num?)?.toInt() ?? 0;
        if (id <= 0 || !seen.add(id)) continue;
        final img = e['image'];
        final mekan = parseEtkinlikMekan(e['mekan']);
        final thumbs = parseEtkinlikThumbs(e['thumbnails'], kApiHost);
        final name = (e['name'] as String?)?.trim() ?? '';
        out.add(
          FeaturedEvent(
            id: id,
            name: name.isNotEmpty ? name : 'Etkinlik',
            date: (e['date'] as String?)?.trim() ?? '',
            time: (e['time'] as String?)?.trim() ?? '',
            image: img is String && img.isNotEmpty
                ? (img.startsWith('http') ? img : '$kApiHost$img')
                : '',
            description: (e['description'] as String?)?.trim() ?? '',
            price: e['price']?.toString().trim() ?? '',
            mekanId: mekan.id,
            mekanAd: mekan.ad,
            mekanIlce: mekan.ilce,
            mekanYayinda: mekan.yayinda,
            thumbSquare: thumbs.square,
            thumbWide: thumbs.wide,
          ),
        );
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Haritada öne çıkan mekan — ERP "Reklam → Haritada Öne Çıkartma"
  /// (`GET /reklam/harita-one-cikan`, HARITA_ONE_CIKAN_API.md). Alan en fazla
  /// 1 kayıt alır; `data` tek obje ya da tek elemanlı liste olabilir, her
  /// kayıt `/reklam/ana-sayfa-populer` ile aynı yapıda (`sure` + `mekan`).
  /// Kayıt yoksa / süresi dolduysa / uç yoksa / koordinatsızsa `null`.
  Future<ApiPlace?> haritaOneCikan() async {
    try {
      final res = await _dio.get(
        '/reklam/harita-one-cikan',
        queryParameters: _locQuery(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      final row = data is List
          ? data.whereType<Map<String, dynamic>>().firstOrNull
          : (data is Map<String, dynamic> ? data : null);
      if (row == null) return null;
      final m = row['mekan'] is Map<String, dynamic>
          ? row['mekan'] as Map<String, dynamic>
          : row;
      final p = _parsePlace(m);
      if (p.id <= 0 || !p.hasCoord) return null;
      // Sunucu süresi dolanı zaten elemeli; yine de bitiş geçtiyse gösterme.
      final sure = row['sure'];
      final bitis = sure is Map
          ? DateTime.tryParse('${sure['bitis'] ?? ''}')
          : null;
      if (bitis != null && bitis.isBefore(DateTime.now())) return null;
      return p;
    } catch (_) {
      return null;
    }
  }

  /// Sponsorlu restoranlar — id'lere göre paralel detay çekimi.
  Future<List<ApiPlace>> sponsorluRestoranlar(List<int> ids) async {
    final results = await Future.wait(ids.map(mekan));
    return results.whereType<ApiPlace>().toList();
  }

  /// Aynı kategoriden **benzer mekanlar** (detay sayfası "Benzer Mekanlar"
  /// rayı). Mevcut mekan ([excludeId]) hariç en çok [limit] mekan döner.
  ///
  /// Yeni bir endpoint gerekmez: mekanın kategorisi mevcut
  /// `/kategoriler/{id}/mekanlar` (veya tam detay) ucuyla listelenir. Sabit
  /// (pinned) restoran varsa öne alınır; id'ler tekilleştirilir.
  Future<List<Place>> benzerMekanlar(
    int categoryId, {
    int excludeId = 0,
    int limit = 10,
  }) async {
    if (categoryId <= 0) return const [];
    try {
      final detail = await kategoriDetay(categoryId, page: 1, limit: limit + 6);
      final seen = <int>{};
      final out = <Place>[];
      for (final p in [
        if (detail.pinned != null) detail.pinned!,
        ...detail.places,
      ]) {
        if (p.id <= 0 || p.id == excludeId) continue;
        if (!seen.add(p.id)) continue;
        out.add(p);
        if (out.length >= limit) break;
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Bir "*-page-settings/{key}" alanındaki `restaurant_ids` dizisini çeker.
  Future<List<int>> _sectionRestaurantIds(String path) async {
    try {
      final res = await _dio.get(path);
      final body = res.data as Map<String, dynamic>;
      if (body['success'] != true) return const [];
      final data = body['data'];
      if (data is! Map<String, dynamic>) return const [];
      final settings = data['settings'];
      if (settings is! Map<String, dynamic>) return const [];
      final ids = settings['restaurant_ids'];
      if (ids is! List) return const [];
      return ids.whereType<num>().map((e) => e.toInt()).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Arama sayfası sponsorlu restoranları (SEARCH_PAGE_SETTINGS.md).
  /// `GET /search-page-settings/sponsorlu_restoranlar` → restaurant_ids,
  /// ardından `/mekanlar/{id}` ile görsel + şehir/ilçe çözülür.
  Future<List<ApiPlace>> aramaSponsorluRestoranlar() async {
    final ids = await _sectionRestaurantIds(
      '/search-page-settings/sponsorlu_restoranlar',
    );
    if (ids.isEmpty) return const [];
    return sponsorluRestoranlar(ids);
  }

  /// Restoran dışı yerler — `GET /yerler?type=<type>` (yeni-endpoints.md).
  /// Kategori değil **post type** bazlıdır (otopark | muze | mesire | plaj).
  /// Redis önbellekli; gerçek sayfalama meta'sı (`total`, `pages`) döner.
  /// [filtreler] verilirse süzme **sunucuda** (AND) yapılır; `total`/`pages`
  /// filtreli kümeye ait olur (YERLER_FILTRE_IDS.md §8). Eşleşmeler listenin
  /// derinlerinde olsa bile ilk sayfada görünür.
  /// [kategori] verilirse yalnız o kategorideki yerler döner (`kategori=`,
  /// sunucuda süzülür; tipin kategorileri `kategorilerTip`'ten gelir).
  /// [bolge] (ilçe id'si, `/ilceler`) verilirse sunucuda o ilçeye süzülür.
  /// Sunucu şu an tek id kabul ediyor (`bolge=1,30` → 0 kayıt;
  /// LISTE_BOLGE_FILTRE.md).
  Future<({List<Place> items, bool hasMore, int? nextPage, int total})> yerler(
    String type, {
    int page = 1,
    int limit = 20,
    List<int>? filtreler,
    int? kategori,
    int? bolge,
    bool acik = false,
  }) async {
    final fq = (filtreler == null || filtreler.isEmpty)
        ? ''
        : (filtreler.toList()..sort()).join(',');
    try {
      final res = await _dio.get(
        '/yerler',
        queryParameters: {
          'type': type,
          'page': page,
          'limit': limit,
          if (fq.isNotEmpty) 'filtreler': fq,
          if (kategori != null && kategori > 0) 'kategori': kategori,
          if (bolge != null && bolge > 0) 'bolge': bolge,
          if (acik) 'acik': 1, // ACIK_SIMDI_FILTRE.md

          ..._locQuery(),
        },
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) {
        return (
          items: const <Place>[],
          hasMore: false,
          nextPage: null,
          total: 0,
        );
      }
      final data = body['data'];
      final items = (data is List)
          ? data
                .whereType<Map<String, dynamic>>()
                .map(_parsePlace)
                .map(_apiToPlace)
                .toList()
          : <Place>[];
      final meta = (body['meta'] as Map?) ?? const {};
      final curPage = (meta['page'] as num?)?.toInt() ?? page;
      final pages = (meta['pages'] as num?)?.toInt() ?? 1;
      final total = (meta['total'] as num?)?.toInt() ?? items.length;
      final hasMore = curPage < pages;
      return (
        items: items,
        hasMore: hasMore,
        nextPage: hasMore ? curPage + 1 : null,
        total: total,
      );
    } catch (_) {
      return (items: const <Place>[], hasMore: false, nextPage: null, total: 0);
    }
  }

  /// [ApiPlace]'i liste kartı için [Place]'e çevirir. Koordinat yoksa mesafe
  /// hesaplanmasın diye lat/lng NaN bırakılır (alt yazıya İl·İlçe yazılır).
  Place _apiToPlace(ApiPlace ap, {bool sponsored = false}) => Place(
    id: ap.id,
    name: ap.name,
    category: 'Mekan',
    subtitle: ap.cityDistrict,
    rating: 0,
    distance: ap.cityDistrict,
    price: '',
    image: ap.image,
    lat: ap.lat ?? double.nan,
    lng: ap.lng ?? double.nan,
    verified: ap.verified,
    sponsored: sponsored,
    filterIds: ap.filterIds,
    ozellikIds: ap.ozellikIds,
    mesafeM: ap.mesafeM,
    calismaSaatleri: ap.calismaSaatleri,

    kampanyaIndirim: ap.kampanyaIndirim,
    date: ap.date,
    bolgeId: ap.bolgeId,
    thumbnail: ap.thumbnail,
    thumbSquare: ap.thumbSquare,
    thumbCard: ap.thumbCard,
    thumbWide: ap.thumbWide,
  );

  /// Bilinen gerçek konumu (beklemeden) sorgu parametresine çevirir. Sunucu
  /// `mesafe_m` eklerse kartlar onu gösterir (MESAFE-MOBIL.md); eklemezse yok
  /// sayılır. Konum izni yoksa hiçbir şey gönderilmez.
  Map<String, dynamic> _locQuery() {
    final me = LocationService.lastReal;
    return me == null ? const {} : {'lat': me.lat, 'lng': me.lng};
  }

  /// `GET /mekanlar` — restoran listesi (yeni → eski sıralı gelir).
  Future<List<ApiPlace>> mekanlar({
    String type = 'restoran',
    int? kategori,
    int page = 1,
    int limit = 20,
  }) async {
    final res = await _dio.get(
      '/mekanlar',
      queryParameters: {
        'type': type,
        'kategori': ?kategori,
        'page': page,
        'limit': limit,
      },
    );
    final body = res.data as Map<String, dynamic>;
    if (body['success'] != true) {
      throw Exception(body['error']?['message'] ?? 'Mekanlar alınamadı');
    }
    return (body['data'] as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(_parsePlace)
        .toList();
  }

  /// Yeni eklenenler. Özel endpoint yayınlıysa onu, değilse `/mekanlar`
  /// listesini (zaten `date DESC` sıralı) kullanır.
  Future<List<ApiPlace>> yeniEklenenler({int limit = 10}) async {
    final special = await _tryList('/mekanlar/yeni-eklenenler', {
      'limit': limit,
    });
    if (special != null) return special;
    return mekanlar(limit: limit);
  }

  /// Yakındakiler (MESAFE-MOBIL.md §2). Konum verilirse sunucu tahmini yol
  /// mesafesine (`mesafe_km`) göre en yakından sıralı döner; uygulamada tekrar
  /// sıralanmaz. Konumsuz çağrı "havuz modu"dur: mesafe ve sıralama yoktur.
  /// Özel uç yayında değilse `/mekanlar` listesine düşer.
  Future<List<ApiPlace>> yakindakiler({
    int limit = 100,
    double? lat,
    double? lng,
  }) async {
    final special = await _tryList('/mekanlar/yakindakiler', {
      'limit': limit,
      if (lat != null && lng != null) 'lat': lat,
      if (lat != null && lng != null) 'lng': lng,
    });
    if (special != null) return special;
    return mekanlar(limit: limit);
  }

  /// Arama — "Mekanlar" sekmesi (`GET /arama?tab=mekan`, arama-yeni-3.md).
  /// İşletme adına göre; sayfalama meta'sı (`total`/`pages`) döner. En az 2
  /// karakter. Taze istemci cache'i varsa ağ turu yapmadan döner.
  ///
  /// [type] mekan tipi (ARAMA_TIP_BAZLI.md): `mekan` | `plaj` | `mesire` |
  /// `otopark`. Verilmezse sunucu varsayılanı (`mekan` = restoran) kullanılır.
  ///
  /// [ozellikler] verilirse `ozellikler=` (virgüllü id, AND) gönderilir;
  /// sunucu desteklemiyorsa yok sayılır (ARAMA_OZELLIK_FILTRE.md).
  Future<({List<SearchResult> items, bool hasMore, int? nextPage, int total})>
  aramaMekan(
    String q, {
    int page = 1,
    int limit = 20,
    String? userId,
    CancelToken? cancelToken,
    double? lat,
    double? lng,
    String? sort,
    List<String>? siralar,
    List<int>? filtreler,
    List<int>? ozellikler,
    String? type,
    int? bolge,
    bool acik = false,
  }) async {
    const empty = (
      items: <SearchResult>[],
      hasMore: false,
      nextPage: null,
      total: 0,
    );
    final term = q.trim();
    if (term.length < 2) return empty;

    final fq = idsCsv(filtreler);
    final oq = idsCsv(ozellikler);
    final sq = siralarCsv(siralar);
    final key =
        '$term|$page|$limit|${sort ?? ''}|$sq|$fq|$oq|${_coordKey(lat, lng)}|${type ?? ''}|${bolge ?? ''}|$acik';
    final c = _mekanCache[key];
    if (c != null && DateTime.now().difference(c.at) < _searchTtl) {
      return (
        items: c.items,
        hasMore: c.hasMore,
        nextPage: c.nextPage,
        total: c.total,
      );
    }

    final res = await _dio.get(
      '/arama',
      queryParameters: {
        'q': term,
        'tab': 'mekan',
        'page': page,
        'limit': limit,
        if (type != null && type.isNotEmpty) 'type': type,
        if (acik) 'acik': 1, // ACIK_SIMDI_FILTRE.md

        if (lat != null && lng != null) 'lat': lat,
        if (lat != null && lng != null) 'lng': lng,
        if (sort != null && sort.isNotEmpty) 'sort': sort,
        if (sq.isNotEmpty) 'siralar': sq,
        if (fq.isNotEmpty) 'filtreler': fq,
        if (oq.isNotEmpty) 'ozellikler': oq,
        // İlçe filtresi: sunucu bugün yok sayıyor, sonuçlar istemcide de
        // süzülüyor (LISTE_BOLGE_FILTRE.md).
        if (bolge != null && bolge > 0) 'bolge': bolge,
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
      },
      cancelToken: cancelToken,
    );
    final body = res.data;
    if (body is! Map || body['success'] != true) return empty;
    final data = body['data'];
    final items = (data is List)
        ? data.whereType<Map<String, dynamic>>().map((j) {
            return SearchResult(
              place: _parsePlace(j),
              matchedProducts:
                  (j['eslesen_urunler'] as List<dynamic>?)
                      ?.whereType<String>()
                      .toList() ??
                  const [],
              matchTypes:
                  (j['eslesme'] as List<dynamic>?)
                      ?.whereType<String>()
                      .toList() ??
                  const [],
              matchedOzellikler:
                  (j['eslesen_ozellikler'] as List<dynamic>?)
                      ?.whereType<String>()
                      .toList() ??
                  const [],
              mesafeM: (j['mesafe_m'] as num?)?.toInt(),
            );
          }).toList()
        : <SearchResult>[];
    final meta = (body['meta'] as Map?) ?? const {};
    final curPage = (meta['page'] as num?)?.toInt() ?? page;
    final pages = (meta['pages'] as num?)?.toInt() ?? 1;
    final total = (meta['total'] as num?)?.toInt() ?? items.length;
    final hasMore = curPage < pages;
    final nextPage = hasMore ? curPage + 1 : null;

    _mekanCache[key] = (
      at: DateTime.now(),
      items: items,
      hasMore: hasMore,
      nextPage: nextPage,
      total: total,
    );
    if (_mekanCache.length > _searchCacheMax) {
      _mekanCache.remove(_mekanCache.keys.first);
    }
    return (items: items, hasMore: hasMore, nextPage: nextPage, total: total);
  }

  /// Arama — "Yemekler" sekmesi (`GET /arama?tab=yemek`, arama-yeni-3.md).
  /// Menü/ürün adına göre; eşleşen ürünler + ait olduğu mekanla döner
  /// (beğeni azalan). Kullanıcı Yemekler sekmesine geçince çağrılır.
  ///
  /// [ozellikler] verilirse `ozellikler=` (virgüllü id, AND) gönderilir;
  /// sunucu desteklemiyorsa yok sayılır (ARAMA_OZELLIK_FILTRE.md).
  Future<({List<FoodResult> items, bool hasMore, int? nextPage, int total})>
  aramaYemek(
    String q, {
    int page = 1,
    int limit = 20,
    String? userId,
    CancelToken? cancelToken,
    double? lat,
    double? lng,
    String? sort,
    List<String>? siralar,
    List<int>? filtreler,
    List<int>? ozellikler,
    int? bolge,
    bool acik = false,
  }) async {
    const empty = (
      items: <FoodResult>[],
      hasMore: false,
      nextPage: null,
      total: 0,
    );
    final term = q.trim();
    if (term.length < 2) return empty;

    final fq = idsCsv(filtreler);
    final oq = idsCsv(ozellikler);
    final sq = siralarCsv(siralar);
    final key =
        '$term|$page|$limit|${sort ?? ''}|$sq|$fq|$oq|${_coordKey(lat, lng)}|${bolge ?? ''}|$acik';
    final c = _yemekCache[key];
    if (c != null && DateTime.now().difference(c.at) < _searchTtl) {
      return (
        items: c.items,
        hasMore: c.hasMore,
        nextPage: c.nextPage,
        total: c.total,
      );
    }

    final res = await _dio.get(
      '/arama',
      queryParameters: {
        'q': term,
        'tab': 'yemek',
        'page': page,
        'limit': limit,
        if (acik) 'acik': 1, // ACIK_SIMDI_FILTRE.md
        if (lat != null && lng != null) 'lat': lat,
        if (lat != null && lng != null) 'lng': lng,
        if (sort != null && sort.isNotEmpty) 'sort': sort,
        if (sq.isNotEmpty) 'siralar': sq,
        if (fq.isNotEmpty) 'filtreler': fq,
        if (oq.isNotEmpty) 'ozellikler': oq,
        // İlçe filtresi: sunucu bugün yok sayıyor, sonuçlar istemcide de
        // süzülüyor (LISTE_BOLGE_FILTRE.md).
        if (bolge != null && bolge > 0) 'bolge': bolge,
        if (userId != null && userId.isNotEmpty) 'user_id': userId,
      },
      cancelToken: cancelToken,
    );
    final body = res.data;
    if (body is! Map || body['success'] != true) return empty;
    final data = body['data'];
    final items = (data is List)
        ? data.whereType<Map<String, dynamic>>().map(_parseFood).toList()
        : <FoodResult>[];
    final meta = (body['meta'] as Map?) ?? const {};
    final curPage = (meta['page'] as num?)?.toInt() ?? page;
    final pages = (meta['pages'] as num?)?.toInt() ?? 1;
    final total = (meta['total'] as num?)?.toInt() ?? items.length;
    final hasMore = curPage < pages;
    final nextPage = hasMore ? curPage + 1 : null;

    _yemekCache[key] = (
      at: DateTime.now(),
      items: items,
      hasMore: hasMore,
      nextPage: nextPage,
      total: total,
    );
    if (_yemekCache.length > _searchCacheMax) {
      _yemekCache.remove(_yemekCache.keys.first);
    }
    return (items: items, hasMore: hasMore, nextPage: nextPage, total: total);
  }

  /// `tab=yemek` yanıtındaki bir ürünü [FoodResult]'a çevirir.
  FoodResult _parseFood(Map<String, dynamic> j) {
    final m = (j['mekan'] as Map?)?.cast<String, dynamic>() ?? const {};
    final sehir = (m['sehir'] ?? '').toString().trim();
    final ilce = (m['ilce'] ?? '').toString().trim();
    final loc = [sehir, ilce].where((s) => s.isNotEmpty).join(' · ');
    final coord = _parseCoord(m['kordinat']);

    String img(dynamic v) {
      if (v is String && v.isNotEmpty) {
        return v.startsWith('http') ? v : '$kApiHost$v';
      }
      return '';
    }

    final thumbs = _parseThumbs(m);
    final place = Place(
      id: (m['id'] as num?)?.toInt() ?? 0,
      name: (m['ad'] as String?)?.trim().isNotEmpty == true
          ? m['ad'] as String
          : 'Mekan',
      category: 'Mekan',
      subtitle: loc,
      rating: 0,
      distance: loc,
      price: '',
      image: img(m['image'] ?? m['thumbnail']),
      lat: coord?.$1 ?? double.nan,
      lng: coord?.$2 ?? double.nan,
      thumbnail: thumbs.thumbnail,
      thumbSquare: thumbs.square,
      thumbCard: thumbs.card,
      thumbWide: thumbs.wide,
      bolgeId: switch (int.tryParse('${m['bolge'] ?? ''}'.trim())) {
        final v? when v > 0 => v,
        _ => null,
      },
      // Bugün `mekan` içinde gelmiyor (ACIK_SIMDI_FILTRE.md); gelirse
      // "Şu an açık olanlar" istemcide de uygulanır.
      calismaSaatleri: parseCalismaSaatleri(m['calisma_saatleri']),
      kampanyaIndirim: parseKampanyaOzet(m['kampanya'])?.oran,
    );

    FoodResult build(
      Map<String, dynamic> u, {
      List<FoodResult> diger = const [],
      int? eslesenSayisi,
    }) => FoodResult(
      ilce: ilce,
      aciklama: (u['aciklama'] as String?)?.trim() ?? '',
      icindekiler: (u['icindekiler'] as String?)?.trim() ?? '',
      kalori: (u['kalori'] as num?)?.toInt(),
      urunId: (u['urun_id'] as num?)?.toInt() ?? 0,
      urun: (u['urun'] as String?)?.trim() ?? '',
      fiyat: u['fiyat']?.toString().trim() ?? '',
      gorsel: img(u['gorsel']),
      begeni: (u['begeni'] as num?)?.toInt() ?? 0,
      // Ürünü kapsayan en yüksek aktif kampanya (KAMPANYA_LISTE_ROZET.md §2).
      kampanyaIndirim: parseKampanyaOzet(u['kampanya'])?.oran,
      indirimliFiyat: parseKampanyaOzet(u['kampanya'])?.indirimliFiyat,
      mekan: place,
      // Canlıda `mekan.mesafe_m`; doküman ürün düzeyinde `mesafe` (metre) diyor.
      mesafeM: parseMesafeM(m) ?? (j['mesafe'] as num?)?.round(),
      diger: diger,
      eslesenSayisi: eslesenSayisi,
    );

    // Gruplu yanıt (ARAMA_YEMEK_GRUPLU.md): kayıt = mekan + en iyi eşleşen
    // `urun` objesi + `diger_urunler[]` + `eslesen_urun_sayisi`.
    final urunObj = j['urun'];
    if (urunObj is Map) {
      final diger =
          (j['diger_urunler'] as List?)
              ?.whereType<Map>()
              .map((d) => build(d.cast<String, dynamic>()))
              .toList() ??
          const <FoodResult>[];
      return build(
        urunObj.cast<String, dynamic>(),
        diger: diger,
        eslesenSayisi: (j['eslesen_urun_sayisi'] as num?)?.toInt(),
      );
    }
    // Bugünkü ürün bazlı yanıt: kayıt = tek ürün + mekan.
    return build(j);
  }

  /// Arama cache anahtarı için konumu ~1.1 km kovaya yuvarlar (yoksa 'none').
  String _coordKey(double? lat, double? lng) {
    if (lat == null || lng == null) return 'none';
    return '${lat.toStringAsFixed(2)},${lng.toStringAsFixed(2)}';
  }

  /// En çok aranan kelimeler (ARAMA_GECMISI.md).
  /// `GET /populer-aramalar?limit=&days=` → terim listesi.
  Future<List<String>> populerAramalar({int limit = 6, int? days}) async {
    try {
      final res = await _dio.get(
        '/populer-aramalar',
        queryParameters: {'limit': limit, 'days': ?days},
      );
      final body = res.data as Map<String, dynamic>;
      if (body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      return data
          .whereType<Map<String, dynamic>>()
          .map((e) => (e['term'] as String?)?.trim() ?? '')
          .where((s) => s.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// ESKİ kaynak — öne çıkan / sponsorlu etkinlikler.
  /// `GET /home-page-settings/sponsorlu_etkinlikler` → çözülmüş `events`.
  /// Ana sayfa artık ERP Reklam'ı kullanıyor ([reklamEtkinlikler],
  /// REKLAM_ALANLARI_MOBIL.md); bu metot geri dönüş gerekirse diye duruyor.
  Future<List<FeaturedEvent>> sponsorluEtkinlikler() async {
    try {
      final res = await _dio.get('/home-page-settings/sponsorlu_etkinlikler');
      final body = res.data as Map<String, dynamic>;
      if (body['success'] != true) return const [];
      final data = body['data'];
      if (data is! Map<String, dynamic>) return const [];
      final settings = data['settings'];
      if (settings is! Map<String, dynamic>) return const [];
      final events = settings['events'];
      if (events is! List) return const [];
      return events.whereType<Map<String, dynamic>>().map((e) {
        String image = '';
        final img = e['image'];
        if (img is String && img.isNotEmpty) {
          image = img.startsWith('http') ? img : '$kApiHost$img';
        }
        return FeaturedEvent(
          id: (e['id'] as num?)?.toInt() ?? 0,
          name: (e['name'] as String?)?.trim().isNotEmpty == true
              ? e['name'] as String
              : 'Etkinlik',
          date: e['date'] as String? ?? '',
          time: e['time'] as String? ?? '',
          image: image,
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Etkinlik detayı (`GET /etkinlikler/{id}`). Listede olmayan alanları
  /// (bugün `mekan`) tamamlamak için detay ekranı açılınca çağrılır.
  /// Bulunamazsa / hatada `null`.
  Future<Etkinlik?> etkinlikDetay(int id) async {
    if (id <= 0) return null;
    try {
      final res = await _dio.get('/etkinlikler/$id');
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      return data is Map<String, dynamic>
          ? Etkinlik.fromJson(data, host: kApiHost)
          : null;
    } catch (_) {
      return null;
    }
  }

  /// Etkinlikler (`GET /etkinlikler`). Sayfalı; `upcoming=true` yalnızca
  /// bugünden sonrasını getirir. Sonuç + sayfalama meta'sı döner.
  Future<({List<Event> items, bool hasMore, int? nextPage, int total})>
  etkinlikler({bool upcoming = true, int page = 1, int limit = 20}) async {
    final res = await _dio.get(
      '/etkinlikler',
      queryParameters: {
        'status': 1,
        // Sunucu yalnız `upcoming=true`'yu tanıyor; `upcoming=1` yok sayılıyor
        // ve tarihi gelmemiş etkinlik olsa da 0 kayıt dönüyordu (canlıda
        // doğrulandı, 14.11.2026).
        if (upcoming) 'upcoming': 'true',
        'page': page,
        'limit': limit,
      },
    );
    final body = res.data as Map<String, dynamic>;
    if (body['success'] != true) {
      throw Exception(body['error']?['message'] ?? 'Etkinlikler alınamadı');
    }
    final data = body['data'];
    final list = (data is List ? data : const [])
        .whereType<Map<String, dynamic>>()
        .map(_parseEvent)
        .toList();
    final meta = (body['meta'] as Map<String, dynamic>?) ?? const {};
    final curPage = (meta['page'] as num?)?.toInt() ?? page;
    final pages = (meta['pages'] as num?)?.toInt() ?? 1;
    final hasMore = meta['has_more'] as bool? ?? (curPage < pages);
    return (
      items: list,
      hasMore: hasMore,
      nextPage:
          (meta['next_page'] as num?)?.toInt() ??
          (hasMore ? curPage + 1 : null),
      total: (meta['total'] as num?)?.toInt() ?? list.length,
    );
  }

  /// Bildirimler (`GET /bildirimler`). Metin HTML'den arındırılır ve aynı
  /// metin birden çok kez gelirse (log + post kayıtları) tek gösterilir.
  Future<List<AppNotification>> bildirimler({
    int page = 1,
    int limit = 30,
  }) async {
    final res = await _dio.get(
      '/bildirimler',
      queryParameters: {'page': page, 'limit': limit},
    );
    final body = res.data as Map<String, dynamic>;
    if (body['success'] != true) {
      throw Exception(body['error']?['message'] ?? 'Bildirimler alınamadı');
    }
    final data = body['data'];
    if (data is! List) return const [];

    final seen = <String>{};
    final out = <AppNotification>[];
    for (final e in data.whereType<Map<String, dynamic>>()) {
      final kaynak = (e['kaynak'] ?? '').toString().trim();
      final id = (e['id'] as num?)?.toInt() ?? 0;
      final baslik = _stripHtml((e['baslik'] as String?) ?? '');
      final mesaj = _stripHtml((e['mesaj'] as String?) ?? '');
      final kampanya = kaynak == 'kampanya';
      // Kampanya: başlık = işletme adı, mesaj = indirim metni (ikisi de
      // gösterilir). Diğerleri eskisi gibi tek metin.
      final text = baslik.isNotEmpty ? baslik : mesaj;
      final body = kampanya && baslik.isNotEmpty && mesaj != baslik
          ? mesaj
          : '';
      if (text.isEmpty) continue;
      // Aynı metni tekrar gösterme (log + post kayıtları). Kampanyada aynı
      // işletmenin farklı kampanyaları olabilir → kaynak + id ile.
      if (!seen.add(kampanya ? 'kampanya:$id' : text)) continue;
      // Cihaz token'ı varsa sunucu `okundu` döner; yoksa (null) yeni sayılır.
      final okundu = e['okundu'];
      out.add(
        AppNotification(
          id: id,
          kaynak: kaynak,
          text: text,
          body: body,
          date: DateTime.tryParse((e['tarih'] as String?)?.trim() ?? ''),
          unread: okundu is bool ? !okundu : true,
          mekanId: (e['mekan_id'] as num?)?.toInt(),
          kampanyaId: (e['kampanya_id'] as num?)?.toInt(),
          kampanyaAktif: e['kampanya_aktif'] != false,
        ),
      );
    }
    return out;
  }

  /// Cihazın tüm bildirimlerini okundu işaretler (`POST /bildirimler/okundu`).
  /// Cihaz token'ı interceptor ile eklenir. Başarılıysa `true`; endpoint
  /// yayında değilse / hata olursa `false` (UI yerel olarak yine işaretler).
  Future<bool> tumunuOkundu() async {
    try {
      final res = await _dio.post('/bildirimler/okundu');
      final body = res.data;
      return body is Map && body['success'] == true;
    } catch (_) {
      return false;
    }
  }

  /// HTML etiketlerini kaldırır ve boşlukları sadeleştirir.
  String _stripHtml(String s) => s
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static const List<String> _trMonths = [
    '', 'Oca', 'Şub', 'Mar', 'Nis', 'May', 'Haz', //
    'Tem', 'Ağu', 'Eyl', 'Eki', 'Kas', 'Ara',
  ];

  /// ISO tarihten ("2025-10-14") gösterime hazır (gün, ayKısa) üretir.
  (String, String) _eventDayMonth(String iso) {
    if (iso.isEmpty) return ('', '');
    final dt = DateTime.tryParse(iso);
    if (dt == null) return ('', '');
    final m = (dt.month >= 1 && dt.month <= 12) ? _trMonths[dt.month] : '';
    return (dt.day.toString(), m);
  }

  /// `/etkinlikler` kaydını [Event]'e çevirir (alan adları esnek eşlenir).
  Event _parseEvent(Map<String, dynamic> j) {
    String? pick(List<String> keys) {
      for (final k in keys) {
        final v = j[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
        if (v is num) return v.toString();
      }
      return null;
    }

    final title = pick(['name', 'title', 'baslik', 'ad']) ?? 'Etkinlik';

    String image = '';
    final img = pick(['image', 'thumbnail', 'gorsel', 'cover', 'kapak']);
    if (img != null) image = img.startsWith('http') ? img : '$kApiHost$img';

    final dateStr = pick(['date', 'tarih', 'start_date', 'baslangic']) ?? '';
    final (day, month) = _eventDayMonth(dateStr);

    final time = pick(['time', 'saat']) ?? '';
    final loc =
        pick([
          'location',
          'konum',
          'yer',
          'mekan',
          'venue',
          'adres',
          'bolge',
        ]) ??
        '';
    // `mekan` metin değil `{id, name, sehir, ilce, yayinda}` objesi gelir
    // (ETKINLIK_EKSIKLER.md §1; bugün listede yok, detayda var).
    final mekan = parseEtkinlikMekan(j['mekan']);
    final mekanAd = mekan.ad;
    final thumbs = parseEtkinlikThumbs(j['thumbnails'], kApiHost);
    final place = [
      loc.isNotEmpty ? loc : mekanAd,
      time,
    ].where((s) => s.isNotEmpty).join(' · ');

    final tag = pick(['kategori', 'category', 'type', 'tur']) ?? '';

    return Event(
      id: (j['id'] as num?)?.toInt() ?? 0,
      title: title,
      image: image,
      place: place,
      tag: tag,
      day: day,
      month: month,
      date: dateStr,
      time: time,
      description: (j['description'] as String?)?.trim() ?? '',
      price: j['price']?.toString().trim() ?? '',
      mekanAd: mekanAd,
      mekanId: mekan.id,
      mekanIlce: mekan.ilce,
      mekanYayinda: mekan.yayinda,
      thumbSquare: thumbs.square,
      thumbWide: thumbs.wide,
    );
  }

  /// Bir listeleme endpoint'ini dener; 404 / success:false / hata olursa null.
  Future<List<ApiPlace>?> _tryList(
    String path,
    Map<String, dynamic> query,
  ) async {
    try {
      final res = await _dio.get(path, queryParameters: query);
      final body = res.data as Map<String, dynamic>;
      if (body['success'] != true) return null;
      final data = body['data'];
      if (data is! List) return null;
      return data.whereType<Map<String, dynamic>>().map(_parsePlace).toList();
    } catch (_) {
      return null;
    }
  }

  ApiPlace _parsePlace(Map<String, dynamic> j) {
    // Görsel: önce image, sonra thumbnail. Tam URL ya da göreli olabilir.
    String image = '';
    for (final key in ['image', 'thumbnail']) {
      final v = j[key];
      if (v is String && v.isNotEmpty) {
        image = v.startsWith('http') ? v : '$kApiHost$v';
        break;
      }
    }

    // Önceden üretilmiş thumbnail'ler (thumbnail-update.md).
    final thumbs = _parseThumbs(j);

    // Koordinat: önce enlem/boylam alanları, sonra "kordinat" metni.
    double? lat = (j['enlem'] as num?)?.toDouble();
    double? lng = (j['boylam'] as num?)?.toDouble();
    if (lat == null || lng == null) {
      final coord = _parseCoord(j['kordinat']);
      if (coord != null) {
        lat = coord.$1;
        lng = coord.$2;
      }
    }
    // "123456" gibi anlamsız/menzil dışı koordinatları ele.
    if (lat != null && (lat < -90 || lat > 90)) lat = null;
    if (lng != null && (lng < -180 || lng > 180)) lng = null;
    if (lat == null || lng == null) {
      lat = null;
      lng = null;
    }

    return ApiPlace(
      id: (j['id'] as num?)?.toInt() ?? 0,
      name: (j['name'] as String?)?.trim().isNotEmpty == true
          ? j['name'] as String
          : 'İsimsiz Mekan',
      image: image,
      lat: lat,
      lng: lng,
      sehir: (j['sehir'] as String?)?.trim() ?? '',
      ilce: (j['ilce'] as String?)?.trim() ?? '',
      verified: j['dogrulanmis'] == true,
      categoryIds:
          (j['kategori_ids'] as List<dynamic>?)
              ?.map((e) => (e as num).toInt())
              .toList() ??
          const [],
      filterIds:
          (j['filtre_ids'] as List<dynamic>?)
              ?.whereType<num>()
              .map((e) => e.toInt())
              .toList() ??
          const [],
      ozellikIds:
          (j['ozellik_ids'] as List<dynamic>?)
              ?.whereType<num>()
              .map((e) => e.toInt())
              .toList() ??
          const [],
      customIcon: (j['custom_ikon'] as String?)?.trim() ?? '',
      isPlus: parsePlusFlag(j),
      thumbnail: thumbs.thumbnail,
      thumbSquare: thumbs.square,
      thumbCard: thumbs.card,
      thumbWide: thumbs.wide,
      mesafeM: parseMesafeM(j),
      calismaSaatleri: parseCalismaSaatleri(j['calisma_saatleri']),
      date: (j['date'] as String?)?.trim() ?? '',
      // `bolge` metin ("23") ya da sayı gelebilir; 0/boş = bilinmiyor.
      bolgeId: switch (int.tryParse('${j['bolge'] ?? ''}'.trim())) {
        final v? when v > 0 => v,
        _ => null,
      },
      kampanyaIndirim: parseKampanyaOzet(j['kampanya'])?.oran,
    );
  }

  /// `thumbnail` + `thumbnails{square,card,wide}` alanlarını (varsa tam URL'e
  /// çevirerek) ayrıştırır (thumbnail-update.md).
  ({String? thumbnail, String? square, String? card, String? wide})
  _parseThumbs(Map<String, dynamic> j) {
    String? abs(dynamic v) {
      if (v is String && v.isNotEmpty) {
        return v.startsWith('http') ? v : '$kApiHost$v';
      }
      return null;
    }

    final tn = j['thumbnails'];
    return (
      thumbnail: abs(j['thumbnail']),
      square: tn is Map ? abs(tn['square']) : null,
      card: tn is Map ? abs(tn['card']) : null,
      wide: tn is Map ? abs(tn['wide']) : null,
    );
  }

  /// "enlem, boylam" metnini (lat, lng) ikilisine çevirir.
  (double, double)? _parseCoord(dynamic raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    final parts = raw.split(',');
    if (parts.length != 2) return null;
    final lat = double.tryParse(parts[0].trim());
    final lng = double.tryParse(parts[1].trim());
    if (lat == null || lng == null) return null;
    return (lat, lng);
  }
}

/// Üye mekan favorileri — `/uye/favoriler` (FAVORILER.md).
///
/// Tüm uçlar **üye token'ı** ister (üye girişi gerekir). Cihaz token'ı yeterli
/// değildir. Ekleme/çıkarma idempotenttir; listeleme sayfalıdır ("daha fazla
/// yükle").
class FavRepository {
  FavRepository._();
  static final FavRepository instance = FavRepository._();

  Dio get _dio => Api.instance.dio;

  Future<Options?> _auth() async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) {
      throw AuthException('Favoriler için giriş yapmalısın.');
    }
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  /// Hız sınırı (429) hatasını kullanıcıya gösterilebilir
  /// [RateLimitException]'a çevirir (rest-api-v2 §4); diğer hataları olduğu
  /// gibi bırakır. UI, favori değişimini geri alıp mesajı gösterir.
  Future<T> _mapRate<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on DioException catch (e) {
      final err = e.error;
      if (err is RateLimitException) throw err;
      if (e.response?.statusCode == 429) {
        throw RateLimitException(
          'Çok fazla istek gönderildi. Lütfen biraz sonra tekrar dene.',
        );
      }
      rethrow;
    }
  }

  /// `POST /uye/favoriler` — favoriye ekler (idempotent). Başarılıysa true.
  Future<bool> ekle(int postId) => _mapRate(() async {
    final res = await _dio.post(
      '/uye/favoriler',
      data: {'post_id': postId},
      options: await _auth(),
    );
    final body = res.data;
    return body is Map && body['success'] == true;
  });

  /// `DELETE /uye/favoriler` — favoriden çıkarır (idempotent). Başarılıysa true.
  Future<bool> cikar(int postId) => _mapRate(() async {
    final res = await _dio.delete(
      '/uye/favoriler',
      data: {'post_id': postId},
      options: await _auth(),
    );
    final body = res.data;
    return body is Map && body['success'] == true;
  });

  /// `GET /uye/favoriler?page=&limit=` — favori mekanları (en yeni önce).
  /// Sayfalama meta'sıyla birlikte döner.
  Future<({List<Place> items, bool hasMore, int? nextPage})> favoriler({
    int page = 1,
    int limit = 20,
  }) async {
    final res = await _dio.get(
      '/uye/favoriler',
      // Konum: sunucu `mesafe_m` eklerse kart km'yi gösterir (kategoriyle aynı).
      queryParameters: {
        'page': page,
        'limit': limit,
        ...HomeRepository.instance._locQuery(),
      },
      options: await _auth(),
    );
    final body = res.data;
    if (body is! Map || body['success'] != true) {
      return (items: const <Place>[], hasMore: false, nextPage: null);
    }
    final data = body['data'];
    final items = (data is List)
        ? data.whereType<Map<String, dynamic>>().map(_favToPlace).toList()
        : <Place>[];
    final meta = (body['meta'] as Map?) ?? const {};
    final hasMore = meta['has_more'] == true;
    final nextPage = (meta['next_page'] as num?)?.toInt();
    return (items: items, hasMore: hasMore, nextPage: nextPage);
  }

  /// Tüm favori mekan id'lerini (sayfalayarak) toplar. Uygulama genelinde
  /// kalp durumlarını göstermek için kullanılır. Aşırı büyümeyi önlemek için
  /// en fazla [maxPages] sayfa okunur.
  Future<Set<int>> tumFavoriIdleri({int maxPages = 25, int limit = 50}) async {
    final ids = <int>{};
    var page = 1;
    for (var i = 0; i < maxPages; i++) {
      final r = await favoriler(page: page, limit: limit);
      for (final p in r.items) {
        if (p.id > 0) ids.add(p.id);
      }
      if (!r.hasMore || r.nextPage == null) break;
      page = r.nextPage!;
    }
    return ids;
  }

  /// Favori listesi kaydını [Place]'e çevirir. Kategori listesiyle aynı
  /// ayrıştırıcıyı ([HomeRepository._parsePlace]) kullanır; böylece çalışma
  /// saatleri (açık/kapalı), `mesafe_m`, doğrulanmış rozeti ve thumbnail'ler
  /// kategori kartındaki gibi gelir. Etiketler de kategori ekranındakiyle
  /// aynıdır: alt yazı tür adı, konum satırı "İl · İlçe · km".
  Place _favToPlace(Map<String, dynamic> j) {
    final ap = HomeRepository.instance._parsePlace(j);
    final type = (j['type'] as String?)?.trim() ?? '';
    final label = switch (type) {
      'plaj' => 'Plaj',
      'mesire' => 'Mesire',
      'otopark' => 'Otopark',
      'muze' => 'Müze',
      _ => 'Restoran',
    };
    final km = LocationService.formatM(ap.mesafeM);
    final parts = [ap.cityDistrict, km].where((s) => s.isNotEmpty).toList();
    return Place(
      id: ap.id,
      name: ap.name,
      category: label,
      subtitle: label,
      rating: 0,
      distance: parts.isEmpty ? 'Konum bilgisi yok' : parts.join(' · '),
      price: '',
      image: ap.image,
      lat: ap.lat ?? double.nan,
      lng: ap.lng ?? double.nan,
      tags: [type.isEmpty ? 'restoran' : type],
      verified: ap.verified,
      favorite: true,
      filterIds: ap.filterIds,
      ozellikIds: ap.ozellikIds,
      mesafeM: ap.mesafeM,
      calismaSaatleri: ap.calismaSaatleri,

      kampanyaIndirim: ap.kampanyaIndirim,
      date: ap.date,
      bolgeId: ap.bolgeId,
      thumbnail: ap.thumbnail,
      thumbSquare: ap.thumbSquare,
      thumbCard: ap.thumbCard,
      thumbWide: ap.thumbWide,
    );
  }
}

/// İşletme rezervasyonu — `/rezervasyon/*` (rezervasyon-api.md).
///
/// Akış: 1) [secenekler] ile işletme Plus mı / bölge-masa-saatler,
/// 2) [kodGonder] telefona SMS OTP, 3) [olustur] kod + bilgilerle kayıt.
/// Kimlik interceptor'dan (cihaz/üye token'ı) gelir.
class RezervasyonRepository {
  RezervasyonRepository._();
  static final RezervasyonRepository instance = RezervasyonRepository._();

  Dio get _dio => Api.instance.dio;

  /// `GET /rezervasyon/secenekler?mekan_id=` — işletme rezervasyona açık mı
  /// (Plus), bölge/masa/çalışma saatleri. Hata/kapalıysa null döner (çağıran
  /// rezervasyon butonunu pasif tutar).
  Future<RezervasyonSecenekler?> secenekler(int mekanId) async {
    if (mekanId <= 0) return null;
    try {
      final res = await _dio.get(
        '/rezervasyon/secenekler',
        queryParameters: {'mekan_id': mekanId},
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      if (data is! Map<String, dynamic>) return null;
      return RezervasyonSecenekler.fromJson(data);
    } catch (_) {
      return null;
    }
  }

  /// `POST /rezervasyon/kod-gonder` — telefona 6 haneli SMS kodu. Başarıda
  /// kodun geçerlilik süresini (sn) döner. 429'da [RateLimitException],
  /// diğer hatalarda [ReservationException] fırlatır.
  Future<int> kodGonder({required int mekanId, required String telefon}) async {
    try {
      final res = await _dio.post(
        '/rezervasyon/kod-gonder',
        data: {'mekan_id': mekanId, 'telefon': telefon},
      );
      final body = res.data;
      if (body is Map && body['success'] == true) {
        final meta = (body['meta'] as Map?) ?? const {};
        return (meta['gecerlilik_sn'] as num?)?.toInt() ?? 300;
      }
      throw ReservationException(
        _rezMessage(body) ?? 'Doğrulama kodu gönderilemedi.',
        detail: _rezDetail(body),
      );
    } on ReservationException {
      rethrow;
    } on DioException catch (e) {
      throw _mapRezError(e, 'Doğrulama kodu gönderilemedi.');
    }
  }

  /// `POST /rezervasyon` — rezervasyon oluşturur. Başarıda `hash` döner.
  /// Doğrulama hatalarında `error.details` kodu taşıyan [ReservationException]
  /// fırlatır (rezervasyon-api.md §3).
  Future<String> olustur({
    required int mekanId,
    required String adSoyad,
    required String telefon,
    required String tarih, // "YYYY-MM-DDTHH:MM"
    required String kod,
    required bool kvkk,
    int kisi = 1,
    int? bolgeId,
    String? masa,
    String? not,
  }) async {
    try {
      final res = await _dio.post(
        '/rezervasyon',
        data: {
          'mekan_id': mekanId,
          'ad_soyad': adSoyad,
          'telefon': telefon,
          'kisi': kisi,
          'tarih': tarih,
          'kod': kod,
          'kvkk': kvkk,
          if (bolgeId != null && bolgeId > 0) 'bolge_id': bolgeId,
          if (masa != null && masa.isNotEmpty) 'masa': masa,
          if (not != null && not.trim().isNotEmpty) 'not': not.trim(),
        },
        // Üye girişliyse rezervasyon üyeye bağlansın ("Rezervasyonlarım",
        // UYE_DEGERLENDIRME_REZERVASYON.md §2). Değilse cihaz token'ı gider.
        options: await _uyeAuthOpt(),
      );
      final body = res.data;
      if (body is Map && body['success'] == true) {
        final data = body['data'];
        final hash = data is Map ? (data['hash'] as String?) : null;
        return hash ?? '';
      }
      throw ReservationException(
        _rezMessage(body) ?? 'Rezervasyon oluşturulamadı.',
        detail: _rezDetail(body),
      );
    } on ReservationException {
      rethrow;
    } on DioException catch (e) {
      throw _mapRezError(e, 'Rezervasyon oluşturulamadı.');
    }
  }

  Future<Options?> _uyeAuthOpt() async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) return null;
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  Exception _mapRezError(DioException e, String fallback) {
    final err = e.error;
    if (err is RateLimitException) return err;
    if (e.response?.statusCode == 429) {
      return RateLimitException(
        _rezMessage(e.response?.data) ??
            'Çok fazla deneme. Lütfen biraz sonra tekrar dene.',
        retryAfter: null,
      );
    }
    return ReservationException(
      _rezMessage(e.response?.data) ?? fallback,
      detail: _rezDetail(e.response?.data),
    );
  }

  String? _rezMessage(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final msg = err['message'];
    return (msg is String && msg.trim().isNotEmpty) ? msg : null;
  }

  String? _rezDetail(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final d = err['details'];
    if (d is String && d.trim().isNotEmpty) return d;
    if (d is Map) {
      if (d['code'] is String) return d['code'] as String;
      // REZERVASYON_SAATLERI.md §3: `{closed: true, rez_saat_disi: true}`.
      // Rezervasyon ayarı dışı daha özel olduğu için önce o.
      if (d['rez_saat_disi'] == true) return 'rez_saat_disi';
      if (d['closed'] == true) return 'closed';
      // Diğer bayrak biçimli ayrıntılar (`{need_code: true}` gibi).
      for (final e in d.entries) {
        if (e.value == true) return '${e.key}';
      }
    }
    return null;
  }
}

/// Kedy'ye gönderilen kullanıcı konumu. Yalnız konum izni verilmişse ve
/// gerçek cihaz konumu biliniyorsa oluşturulur (varsayılan merkez asla).
class KedyKonum {
  final double lat;
  final double lng;
  final String ilce; // reverse geocoding (yoksa '')
  final String sehir;
  const KedyKonum({
    required this.lat,
    required this.lng,
    this.ilce = '',
    this.sehir = '',
  });

  Map<String, dynamic> toJson() => {
    'lat': lat,
    'lng': lng,
    if (ilce.isNotEmpty) 'ilce': ilce,
    if (sehir.isNotEmpty) 'sehir': sehir,
  };
}

/// Kedy yapay zeka asistanı — `/kedy` ve `/kedy/gecmis` (app-kedy.md).
///
/// Mobil API bir proxy'dir; istek `kedy.gezgah.com`'a `source=app` ile iletilir.
/// Kimlik interceptor'dan (cihaz/üye token'ı) gelir. Üye girişliyse geçmiş
/// sunucuda tutulur; anonimde istemci `history` gönderebilir.
class KedyRepository {
  KedyRepository._();
  static final KedyRepository instance = KedyRepository._();

  Dio get _dio => Api.instance.dio;

  /// `POST /kedy` — kullanıcının mesajını gönderir, asistan yanıtını döner.
  /// [postId] "bu işletme" bağlamı; [history] yalnız anonim kullanıcıda
  /// gönderilir. 429'da [RateLimitException], diğer hatalarda [KedyException].
  Future<KedyAnswer> sor({
    required String message,
    int? postId,
    String lang = 'tr',
    List<KedyMessage>? history,
    KedyKonum? konum,
  }) async {
    try {
      // Üye girişliyse üye token'ıyla gönder → sunucu geçmişi üyeye (app_id)
      // bağlar ve kalıcı saklar. Anonimde interceptor cihaz token'ını ekler.
      final res = await _dio.post(
        '/kedy',
        data: {
          'message': message,
          if (postId != null && postId > 0) 'postId': postId,
          'lang': lang,
          if (history != null && history.isNotEmpty)
            'history': history.map((m) => m.toJson()).toList(),
          // Konum izni verilmişse kullanıcının konumu (KEDY_ZENGIN_YANIT.md
          // §1). Eskiden hiç gönderilmiyordu; Kedy kullanıcının nerede
          // olduğunu bilmiyordu.
          if (konum != null) ...{
            'lat': konum.lat,
            'lng': konum.lng,
            'konum': konum.toJson(),
          },
          // Mobil zengin yanıtı (kartlar + öneriler) okuyabiliyor.
          'format': 'zengin',
        },
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is Map && body['success'] == true) {
        final data = body['data'];
        final answer = data is Map ? (data['answer'] as String?) : null;
        final kartlar = data is Map
            ? KedyKart.parseList(data['kartlar'] ?? data['cards'])
            : const <KedyKart>[];
        final oneriler = data is Map
            ? KedyKart.parseStrings(data['oneriler'] ?? data['suggestions'])
            : const <String>[];
        if ((answer != null && answer.trim().isNotEmpty) ||
            kartlar.isNotEmpty) {
          return KedyAnswer(
            answer?.trim() ?? '',
            kartlar: kartlar,
            oneriler: oneriler,
          );
        }
        return const KedyAnswer(
          'Şu an yanıt veremedim. Biraz sonra tekrar dener misin?',
        );
      }
      // Plus gerektiren erişim (UYELIK_PLUS.md §7): 403 → paywall'a yönlendir.
      if (res.statusCode == 403 || _kedyDetail(body) == 'plus_gerekli') {
        throw PlusRequiredException(
          _kedyMessage(body) ?? 'Kedy, Gezgah Plus üyeliği gerektirir.',
          girisGerekli:
              _kedyDetail(body) == 'giris_gerekli' ||
              (await Api.instance.uyeToken)?.isEmpty != false,
        );
      }
      throw KedyException(_kedyMessage(body) ?? 'Kedy yanıt veremedi.');
    } on PlusRequiredException {
      rethrow;
    } on KedyException {
      rethrow;
    } on DioException catch (e) {
      final err = e.error;
      if (err is RateLimitException) throw err;
      if (e.response?.statusCode == 429) {
        throw RateLimitException(
          _kedyMessage(e.response?.data) ??
              'Kedy şu an çok yoğun. Biraz sonra tekrar dene.',
        );
      }
      if (e.response?.statusCode == 403) {
        throw PlusRequiredException(
          _kedyMessage(e.response?.data) ??
              'Kedy, Gezgah Plus üyeliği gerektirir.',
        );
      }
      throw KedyException(
        'Kedy\'ye ulaşılamadı. İnternet bağlantını kontrol et.',
      );
    }
  }

  String? _kedyDetail(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final d = err['details'];
    if (d is String && d.trim().isNotEmpty) return d;
    if (d is Map) {
      if (d['plus_gerekli'] == true) return 'plus_gerekli';
      if (d['giris_gerekli'] == true) return 'giris_gerekli';
      if (d['code'] is String) return d['code'] as String;
    }
    return null;
  }

  /// `GET /kedy/gecmis?days=` — giriş yapmış üyenin son N günlük geçmişi.
  /// Anonim kullanıcıda / hatada boş liste döner.
  Future<List<KedyMessage>> gecmis({int days = 7}) async {
    try {
      final res = await _dio.get(
        '/kedy/gecmis',
        queryParameters: {'days': days},
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      final list = data is Map ? data['history'] : null;
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(KedyMessage.fromJson)
          .where((m) => m.content.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Üye token'ı varsa Authorization başlığını döndürür (sunucu geçmişi üyeye
  /// bağlasın). Yoksa null → interceptor cihaz token'ını ekler (anonim).
  Future<Options?> _uyeAuth() async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) return null;
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  String? _kedyMessage(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is Map) {
      final msg = err['message'];
      if (msg is String && msg.trim().isNotEmpty) return msg;
    }
    return null;
  }
}

/// Gezgah Plus (IAP) — `/uye/plus/*` (UYELIK_PLUS.md §4). Durum sorgusu ve
/// store makbuzu doğrulama. Kimlik üye token'ıyla gönderilir (KedyRepository
/// `_uyeAuth` deseni); üye değilse durum anonim sorgulanır, doğrulama 401 verir.
class PlusRepository {
  PlusRepository._();
  static final PlusRepository instance = PlusRepository._();

  Dio get _dio => Api.instance.dio;

  /// `GET /uye/plus/durum` — üyenin Plus durumu + ürün bilgisi (fiyat/store id).
  /// Hata/oturumsuz durumda varsayılan (pasif) [PlusDurum] döner.
  Future<PlusDurum> durum() async {
    try {
      final res = await _dio.get('/uye/plus/durum', options: await _uyeAuth());
      final body = res.data;
      if (body is! Map || body['success'] != true) return const PlusDurum();
      final data = body['data'];
      final plus = data is Map ? data['plus'] : null;
      return plus is Map<String, dynamic>
          ? PlusDurum.fromJson(plus)
          : const PlusDurum();
    } catch (_) {
      return const PlusDurum();
    }
  }

  /// `POST /uye/plus/dogrula` — store makbuzunu backend'e doğrulatır. Başarıda
  /// güncel [AppUser] (plus dahil) döner. 402'de (makbuz doğrulanamadı) veya
  /// 401'de (üye değil) [PlusException] fırlatır (UYELIK_PLUS.md §4.2).
  Future<AppUser> dogrula({
    required String platform, // "ios" | "android"
    String? receipt, // iOS: base64 appStoreReceipt
    String? purchaseToken, // Android: purchase token
    String? productId, // Android: ürün kimliği
  }) async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) {
      throw PlusException('Satın alma için giriş yapmalısın.', detail: 'giris');
    }
    try {
      final res = await _dio.post(
        '/uye/plus/dogrula',
        data: {
          'platform': platform,
          if (receipt != null && receipt.isNotEmpty) 'receipt': receipt,
          if (purchaseToken != null && purchaseToken.isNotEmpty)
            'purchase_token': purchaseToken,
          if (productId != null && productId.isNotEmpty)
            'product_id': productId,
        },
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) {
        throw PlusException(
          _plusMessage(body) ?? 'Satın alma doğrulanamadı.',
          detail: _plusDetail(body),
        );
      }
      final data = body['data'];
      final uye = data is Map ? data['uye'] : null;
      if (uye is Map<String, dynamic>) return AppUser.fromJson(uye);
      throw PlusException('Satın alma doğrulandı ancak profil alınamadı.');
    } on PlusException {
      rethrow;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 401) {
        throw PlusException(
          'Satın alma için giriş yapmalısın.',
          detail: 'giris',
        );
      }
      throw PlusException(
        _plusMessage(e.response?.data) ?? 'Satın alma doğrulanamadı.',
        detail: _plusDetail(e.response?.data),
      );
    }
  }

  /// Üye token'ı varsa Authorization başlığını döndürür; yoksa null (anonim →
  /// interceptor cihaz token'ını ekler).
  Future<Options?> _uyeAuth() async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) return null;
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  String? _plusMessage(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final msg = err['message'];
    return (msg is String && msg.trim().isNotEmpty) ? msg : null;
  }

  String? _plusDetail(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final d = err['details'];
    if (d is String && d.trim().isNotEmpty) return d;
    if (d is Map && d['code'] is String) return d['code'] as String;
    return null;
  }
}

/// Gezi rotaları hataları (UYELIK_PLUS.md §6). Kullanıcıya gösterilebilir mesaj.
class RotaException implements Exception {
  final String message;
  RotaException(this.message);
  @override
  String toString() => message;
}

/// Gezi rotaları — `/uye/rotalar/*` (UYELIK_PLUS.md §6). Okuma serbest;
/// oluşturma/düzenleme Plus ister (403 → [PlusRequiredException]). Kimlik üye
/// token'ıyla gönderilir (KedyRepository `_uyeAuth` deseni).
class RotaRepository {
  RotaRepository._();
  static final RotaRepository instance = RotaRepository._();

  Dio get _dio => Api.instance.dio;

  /// `GET /uye/rotalar` — üyenin rotaları (durak sayısıyla). Hatada boş liste.
  Future<List<GeziRota>> rotalar() async {
    try {
      final res = await _dio.get('/uye/rotalar', options: await _uyeAuth());
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      final list = data is Map ? (data['rotalar'] ?? data['items']) : data;
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map((j) => GeziRota.fromJson(j, host: kApiHost))
          .where((r) => r.id > 0)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// `GET /rotalar` — keşfet akışı: herkese açık rotalar (sahip bilgisiyle),
  /// en yeni üstte. Üye olmak şart değil (cihaz token'ı yeterli). [uyeId]
  /// verilirse yalnız o üyenin herkese açık rotaları (UYELIK_PLUS.md §6.1).
  Future<({List<GeziRota> items, bool hasMore, int? nextPage, int total})>
  kesfet({
    int? uyeId,
    int page = 1,
    int limit = 20,
    String? sort, // yeni | begeni | fiyat_artan | fiyat_azalan | mesafe
    String? tip, // restoran | mesire | plaj
    int? ilce, // ilçe id
    double? lat,
    double? lng,
    int? mesafeM,
  }) async {
    const empty = (
      items: <GeziRota>[],
      hasMore: false,
      nextPage: null,
      total: 0,
    );
    try {
      final res = await _dio.get(
        '/rotalar',
        queryParameters: {
          if (uyeId != null && uyeId > 0) 'uye_id': uyeId,
          'page': page,
          'limit': limit,
          if (sort != null && sort.isNotEmpty && sort != 'yeni') 'sort': sort,
          if (tip != null && tip.isNotEmpty) 'tip': tip,
          if (ilce != null && ilce > 0) 'ilce': ilce,
          if (lat != null && lng != null) 'lat': lat,
          if (lat != null && lng != null) 'lng': lng,
          if (mesafeM != null && mesafeM > 0) 'mesafe_m': mesafeM,
        },
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return empty;
      final data = body['data'];
      final list = (data is List)
          ? data
                .whereType<Map<String, dynamic>>()
                .map((j) => GeziRota.fromJson(j, host: kApiHost))
                .where((r) => r.id > 0)
                .toList()
          : <GeziRota>[];
      final meta = (body['meta'] as Map?) ?? const {};
      return (
        items: list,
        hasMore: meta['has_more'] == true,
        nextPage: (meta['next_page'] as num?)?.toInt(),
        total: (meta['total'] as num?)?.toInt() ?? list.length,
      );
    } catch (_) {
      return empty;
    }
  }

  /// `GET /rotalar/populer` — en çok etkileşim (beğeni + yorum) alan herkese
  /// açık rotalar (ROTA_POPULER.md). Cihaz/üye token'ı yeterli; hatada boş liste.
  Future<List<GeziRota>> populer({int limit = 10}) async {
    try {
      final res = await _dio.get(
        '/rotalar/populer',
        queryParameters: {'limit': limit},
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      return data
          .whereType<Map<String, dynamic>>()
          .map((j) => GeziRota.fromJson(j, host: kApiHost))
          .where((r) => r.id > 0)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// `GET /uye/profil/{id}` — üyenin herkese açık profili + rotaları (sayfalı,
  /// PROFIL_VE_ROTA_URUN.md §2). Cihaz/üye token'ı yeterli; hata/boşta null.
  Future<
    ({
      UyeProfil profil,
      List<GeziRota> rotalar,
      bool hasMore,
      int? nextPage,
      int total,
    })?
  >
  profil(int uyeId, {int page = 1, int limit = 20}) async {
    if (uyeId <= 0) return null;
    try {
      final res = await _dio.get(
        '/uye/profil/$uyeId',
        queryParameters: {'page': page, 'limit': limit},
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      if (data is! Map) return null;
      final p = data['profil'];
      if (p is! Map<String, dynamic>) return null;
      final list = (data['rotalar'] is List)
          ? (data['rotalar'] as List)
                .whereType<Map<String, dynamic>>()
                .map((j) => GeziRota.fromJson(j, host: kApiHost))
                .where((r) => r.id > 0)
                .toList()
          : <GeziRota>[];
      final meta = (body['meta'] as Map?) ?? const {};
      return (
        profil: UyeProfil.fromJson(p, host: kApiHost),
        rotalar: list,
        hasMore: meta['has_more'] == true,
        nextPage: (meta['next_page'] as num?)?.toInt(),
        total: (meta['total'] as num?)?.toInt() ?? list.length,
      );
    } catch (_) {
      return null;
    }
  }

  /// `GET /uye/rotalar/{id}` — rota detayı (sıralı duraklar + yorumlar + sahip).
  Future<GeziRota?> detay(int id) async {
    if (id <= 0) return null;
    try {
      final res = await _dio.get('/uye/rotalar/$id', options: await _uyeAuth());
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      final rota = data is Map ? (data['rota'] ?? data) : null;
      return rota is Map<String, dynamic>
          ? GeziRota.fromJson(rota, host: kApiHost)
          : null;
    } catch (_) {
      return null;
    }
  }

  /// `POST /uye/rotalar` — rota oluştur (giriş gerekli). Oluşan rotayı döner.
  Future<GeziRota> olustur({
    required String baslik,
    String? aciklama,
    String gorunurluk = 'gizli',
    bool yorumlarAcik = true,
  }) async {
    final res = await _post('/uye/rotalar', {
      'baslik': baslik.trim(),
      if (aciklama != null && aciklama.trim().isNotEmpty)
        'aciklama': aciklama.trim(),
      'gorunurluk': gorunurluk,
      'yorumlar_acik': yorumlarAcik,
    });
    final data = res is Map ? (res['rota'] ?? res) : null;
    if (data is Map<String, dynamic>) {
      return GeziRota.fromJson(data, host: kApiHost);
    }
    throw RotaException('Rota oluşturulamadı.');
  }

  /// `POST /uye/rotalar/{id}/guncelle` — rota bilgisi güncelle (giriş gerekli).
  Future<void> guncelle(
    int id, {
    required String baslik,
    String? aciklama,
    String gorunurluk = 'gizli',
    bool yorumlarAcik = true,
  }) async {
    await _post('/uye/rotalar/$id/guncelle', {
      'baslik': baslik.trim(),
      'aciklama': aciklama?.trim() ?? '',
      'gorunurluk': gorunurluk,
      'yorumlar_acik': yorumlarAcik,
    });
  }

  /// `GET /uye/rotalar/{id}/yorumlar` — rota yorumları (sayfalı, en yeni üstte,
  /// rota-yorumlar.md §4). Cihaz/üye token'ı yeterli. Gizli başkasının rotası
  /// için boş döner. Meta'daki `yorumlar_acik` de gelir.
  Future<
    ({
      List<RotaYorum> items,
      bool hasMore,
      int? nextPage,
      int total,
      bool yorumlarAcik,
    })
  >
  yorumlar(int id, {int page = 1, int limit = 20}) async {
    if (id <= 0) {
      return (
        items: <RotaYorum>[],
        hasMore: false,
        nextPage: null,
        total: 0,
        yorumlarAcik: true,
      );
    }
    try {
      final res = await _dio.get(
        '/uye/rotalar/$id/yorumlar',
        queryParameters: {'page': page, 'limit': limit},
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) {
        return (
          items: <RotaYorum>[],
          hasMore: false,
          nextPage: null,
          total: 0,
          yorumlarAcik: true,
        );
      }
      final data = body['data'];
      final list = (data is List)
          ? data
                .whereType<Map<String, dynamic>>()
                .map((j) => RotaYorum.fromJson(j, host: kApiHost))
                .toList()
          : <RotaYorum>[];
      final meta = (body['meta'] as Map?) ?? const {};
      return (
        items: list,
        hasMore: meta['has_more'] == true,
        nextPage: (meta['next_page'] as num?)?.toInt(),
        total: (meta['total'] as num?)?.toInt() ?? list.length,
        yorumlarAcik: meta['yorumlar_acik'] == null
            ? true
            : (meta['yorumlar_acik'] == true || meta['yorumlar_acik'] == 1),
      );
    } catch (_) {
      return (
        items: <RotaYorum>[],
        hasMore: false,
        nextPage: null,
        total: 0,
        yorumlarAcik: true,
      );
    }
  }

  /// `POST /uye/rotalar/{id}/yorum` — yorum ekle (giriş yapmış üye,
  /// rota-yorumlar.md §3). Eklenen yorumu ve güncel toplam sayıyı döner.
  /// Yorumlar kapalıysa/gizli rota erişimi yoksa 403 → [RotaException].
  Future<({RotaYorum yorum, int yorumSayisi})> yorumEkle(
    int id,
    String yorum,
  ) async {
    final res = await _post('/uye/rotalar/$id/yorum', {'yorum': yorum.trim()});
    final d = res is Map ? res : const {};
    final y = d['yorum'];
    if (y is Map<String, dynamic>) {
      return (
        yorum: RotaYorum.fromJson(y, host: kApiHost),
        yorumSayisi: (d['yorum_sayisi'] as num?)?.toInt() ?? 0,
      );
    }
    throw RotaException('Yorum eklenemedi.');
  }

  /// `DELETE /uye/rotalar/{id}/yorum` — yorum sil (yazan üye veya rota sahibi,
  /// rota-yorumlar.md §5). Güncel toplam yorum sayısını döner.
  Future<int> yorumSil(int id, int yorumId) async {
    final data = await _sendData(
      () async => _dio.delete(
        '/uye/rotalar/$id/yorum',
        data: {'yorum_id': yorumId},
        options: await _uyeAuth(),
      ),
    );
    return (data is Map ? (data['yorum_sayisi'] as num?)?.toInt() : null) ?? 0;
  }

  /// `POST /uye/rotalar/{id}/yorum/begen` — yorumu beğen (👍, rota-yorum-begeni.md).
  Future<YorumTepki> yorumBegen(int id, int yorumId) async {
    final res = await _post('/uye/rotalar/$id/yorum/begen', {
      'yorum_id': yorumId,
    });
    return YorumTepki.fromData(res);
  }

  /// `DELETE /uye/rotalar/{id}/yorum/begen` — beğeniyi kaldır.
  Future<YorumTepki> yorumBegenKaldir(int id, int yorumId) async {
    final data = await _sendData(
      () async => _dio.delete(
        '/uye/rotalar/$id/yorum/begen',
        data: {'yorum_id': yorumId},
        options: await _uyeAuth(),
      ),
    );
    return YorumTepki.fromData(data);
  }

  /// `POST /uye/rotalar/{id}/yorum/begenme` — yorumu beğenme (👎).
  Future<YorumTepki> yorumBegenme(int id, int yorumId) async {
    final res = await _post('/uye/rotalar/$id/yorum/begenme', {
      'yorum_id': yorumId,
    });
    return YorumTepki.fromData(res);
  }

  /// `DELETE /uye/rotalar/{id}/yorum/begenme` — beğenmemeyi kaldır.
  Future<YorumTepki> yorumBegenmeKaldir(int id, int yorumId) async {
    final data = await _sendData(
      () async => _dio.delete(
        '/uye/rotalar/$id/yorum/begenme',
        data: {'yorum_id': yorumId},
        options: await _uyeAuth(),
      ),
    );
    return YorumTepki.fromData(data);
  }

  /// `GET /rotalar/paylasim-sablonlari?format=` — Instagram paylaşım
  /// şablonları (ROTA_PAYLASIM_SABLON_API.md). Önizleme görseli olmayan
  /// kayıtlar ve başka biçimin şablonları elenir. Uç yoksa / hata / boşsa
  /// boş liste döner; mobil o zaman yerel örnek şablonları gösterir.
  /// Başarılı yanıt biçim başına 10 dk bellekte tutulur.
  Future<List<PaylasimSablon>> paylasimSablonlari(String format) async {
    final hit = _sablonCache[format];
    if (hit != null &&
        DateTime.now().difference(hit.at) < const Duration(minutes: 10)) {
      return hit.list;
    }
    try {
      final res = await _dio.get(
        '/rotalar/paylasim-sablonlari',
        queryParameters: {'format': format},
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      if (data is! List) return const [];
      final list = data
          .whereType<Map<String, dynamic>>()
          .map(PaylasimSablon.fromJson)
          .where(
            (s) =>
                s.id > 0 &&
                s.onizleme.isNotEmpty &&
                (s.format.isEmpty || s.format == format),
          )
          .toList();
      if (list.isNotEmpty) {
        _sablonCache[format] = (at: DateTime.now(), list: list);
      }
      return list;
    } catch (_) {
      return const [];
    }
  }

  final Map<String, ({DateTime at, List<PaylasimSablon> list})> _sablonCache =
      {};

  /// `GET /uye/rotalar/{id}/paylasim` — Instagram paylaşım görsel(ler)i üretir
  /// (rota-paylasim-gorseli.md). [format]: `story` (1080×1920) | `post`
  /// (1080×1350). [sablon] verilirse o şablonla üretilir
  /// (ROTA_PAYLASIM_SABLON_API.md). Sıralı görsel URL listesini döner
  /// (hata/boşta boş liste).
  Future<List<String>> paylasimGorseli(
    int id, {
    String format = 'story',
    int? sablon,
  }) async {
    if (id <= 0) return const [];
    try {
      final res = await _dio.get(
        '/uye/rotalar/$id/paylasim',
        queryParameters: {
          'format': format,
          if (sablon != null && sablon > 0) 'sablon': sablon,
        },
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      final list = data is Map ? data['gorseller'] : null;
      if (list is! List) return const [];
      return list
          .whereType<String>()
          .map((u) => u.trim())
          .where((u) => u.isNotEmpty)
          .map((u) => u.startsWith('http') ? u : '$kApiHost$u')
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// `DELETE /uye/rotalar/{id}` — rota sil.
  Future<void> sil(int id) async {
    await _send(
      () async => _dio.delete('/uye/rotalar/$id', options: await _uyeAuth()),
    );
  }

  /// `GET /uye/rotalar/mekan-menu?post_id=` — mekanın QR menüsü (durağa ürün
  /// bağlamak için seçici). Cihaz/üye token'ı yeterli; menü yoksa boş liste
  /// (PROFIL_VE_ROTA_URUN.md §1.1).
  Future<List<MekanMenuKategori>> mekanMenu(int postId) async {
    if (postId <= 0) return const [];
    try {
      final res = await _dio.get(
        '/uye/rotalar/mekan-menu',
        queryParameters: {'post_id': postId},
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      final menu = data is Map ? data['menu'] : null;
      if (menu is! List) return const [];
      return menu
          .whereType<Map<String, dynamic>>()
          .map(MekanMenuKategori.fromJson)
          .where((k) => k.urunler.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// `POST /uye/rotalar/{id}/mekan` — sona mekan ekle (giriş gerekli). [qrId]
  /// verilirse durağa QR menü ürünü bağlanır. Yeni durak id'sini döner.
  Future<int> mekanEkle(
    int id, {
    required int postId,
    String? yorum,
    int? qrId,
  }) async {
    final res = await _post('/uye/rotalar/$id/mekan', {
      'post_id': postId,
      if (yorum != null && yorum.trim().isNotEmpty) 'yorum': yorum.trim(),
      if (qrId != null && qrId > 0) 'qr_id': qrId,
    });
    final d = res is Map ? res : const {};
    return (d['durak_id'] as num?)?.toInt() ?? 0;
  }

  /// `POST /uye/rotalar/{id}/konum` — serbest **konum** durağı ekle (
  /// rota-konum-durak.md). Kullanıcının bulunduğu lat/lng + opsiyonel ad/adres/
  /// yorum/görsel. Yeni durak id'sini döner. [gorselBase64] data URI/base64.
  Future<int> konumEkle(
    int id, {
    required double lat,
    required double lng,
    String? ad,
    String? adres,
    String? yorum,
    String? gorselBase64,
  }) async {
    final res = await _post('/uye/rotalar/$id/konum', {
      'lat': lat,
      'lng': lng,
      if (ad != null && ad.trim().isNotEmpty) 'ad': ad.trim(),
      if (adres != null && adres.trim().isNotEmpty) 'adres': adres.trim(),
      if (yorum != null && yorum.trim().isNotEmpty) 'yorum': yorum.trim(),
      if (gorselBase64 != null && gorselBase64.isNotEmpty)
        'gorsel': gorselBase64,
    });
    final d = res is Map ? res : const {};
    return (d['durak_id'] as num?)?.toInt() ?? 0;
  }

  /// `GET /uye/rotalar/place/autocomplete` — Google Places otomatik tamamlama
  /// (rota-place-arama.md §1, Gezgah dışı yerler). En az 2 karakter; kısa/boş
  /// veya hata durumunda boş liste. [session] aynı arama oturumunda detayla
  /// paylaşılır (faturalamayı ucuzlatır).
  Future<List<PlaceTahmin>> placeAutocomplete(
    String q, {
    double? lat,
    double? lng,
    String? session,
  }) async {
    if (q.trim().length < 2) return const [];
    try {
      final res = await _dio.get(
        '/uye/rotalar/place/autocomplete',
        queryParameters: {
          'q': q.trim(),
          if (lat != null && lng != null) 'lat': lat,
          if (lat != null && lng != null) 'lng': lng,
          if (session != null && session.isNotEmpty) 'session': session,
        },
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return const [];
      final data = body['data'];
      final list = data is Map ? data['tahminler'] : null;
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(PlaceTahmin.fromJson)
          .where((t) => t.placeId.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// `GET /uye/rotalar/place/detay` — seçilen Google yerinin ad/adres/lat/lng
  /// detayı (rota-place-arama.md §2). Hata/boşta null.
  Future<PlaceDetay?> placeDetay(String placeId, {String? session}) async {
    if (placeId.isEmpty) return null;
    try {
      final res = await _dio.get(
        '/uye/rotalar/place/detay',
        queryParameters: {
          'place_id': placeId,
          if (session != null && session.isNotEmpty) 'session': session,
        },
        options: await _uyeAuth(),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return null;
      final data = body['data'];
      return data is Map<String, dynamic> ? PlaceDetay.fromJson(data) : null;
    } catch (_) {
      return null;
    }
  }

  /// `POST /uye/rotalar/{id}/mekan` — **çoklu** durak ekle (
  /// rota-coklu-mekan-ekleme.md). Kısmi başarı olabilir: [eklenen] eklenen
  /// sayısı, [atlanan] eklenemeyenler (`{post_id, neden}`). Hiçbiri eklenemezse
  /// [RotaException]. Aynı `post_id` birden çok kez (farklı ürünlerle) verilebilir.
  Future<({int eklenen, List<Map<String, dynamic>> atlanan})> mekanlarEkle(
    int id,
    List<({int postId, List<int> qrIds, String? yorum})> duraklar,
  ) async {
    final res = await _post('/uye/rotalar/$id/mekan', {
      'duraklar': [
        for (final d in duraklar)
          {
            'post_id': d.postId,
            // Durağa birden çok ürün: qr_ids[] (rota-coklu-yemek.md).
            if (d.qrIds.isNotEmpty) 'qr_ids': d.qrIds,
            if (d.yorum != null && d.yorum!.trim().isNotEmpty)
              'yorum': d.yorum!.trim(),
          },
      ],
    });
    final data = res is Map ? res : const {};
    final atlanan = (data['atlanan'] is List)
        ? (data['atlanan'] as List).whereType<Map<String, dynamic>>().toList()
        : <Map<String, dynamic>>[];
    return (
      eklenen: (data['eklenen_sayisi'] as num?)?.toInt() ?? 0,
      atlanan: atlanan,
    );
  }

  /// `POST /uye/rotalar/{id}/mekan/guncelle` — durağın yorumunu ve/veya **ürün
  /// kümesini** güncelle (rota-coklu-yemek.md §5). [qrIds] verilirse
  /// durağın tüm ürün listesi bununla değiştirilir (boş liste = temizle);
  /// null → ürünlere dokunma.
  Future<void> durakGuncelle(
    int id, {
    required int durakId,
    String? yorum,
    List<int>? qrIds,
  }) async {
    await _post('/uye/rotalar/$id/mekan/guncelle', {
      'durak_id': durakId,
      if (yorum != null) 'yorum': yorum.trim(),
      'qr_ids': ?qrIds,
    });
  }

  /// `POST /uye/rotalar/{id}/mekan/urun-ekle` — durağa tek ürün ekle (idempotent).
  Future<void> durakUrunEkle(
    int id, {
    required int durakId,
    required int qrId,
  }) async {
    await _post('/uye/rotalar/$id/mekan/urun-ekle', {
      'durak_id': durakId,
      'qr_id': qrId,
    });
  }

  /// `DELETE /uye/rotalar/{id}/mekan/urun` — durağın bir ürününü kaldır.
  Future<void> durakUrunSil(
    int id, {
    required int durakId,
    required int qrId,
  }) async {
    await _send(
      () async => _dio.delete(
        '/uye/rotalar/$id/mekan/urun',
        data: {'durak_id': durakId, 'qr_id': qrId},
        options: await _uyeAuth(),
      ),
    );
  }

  /// `POST /uye/rotalar/{id}/mekan/gorsel` — durağa fotoğraf yükle (
  /// rota-durak-gorsel.md). [base64] data URI/çıplak base64. Yeni görseli döner
  /// (id + url); durak başına en çok 10 (aşılırsa [RotaException]).
  Future<DurakGorsel> durakGorselYukle(
    int id, {
    required int durakId,
    required String base64,
  }) async {
    final res = await _post('/uye/rotalar/$id/mekan/gorsel', {
      'durak_id': durakId,
      'gorsel': base64,
    });
    final g = res is Map ? res['gorsel'] : null;
    if (g is Map<String, dynamic>) {
      return DurakGorsel.fromJson(g, host: kApiHost);
    }
    throw RotaException('Fotoğraf yüklenemedi.');
  }

  /// `DELETE /uye/rotalar/{id}/mekan/gorsel` — durak fotoğrafını sil.
  Future<void> durakGorselSil(
    int id, {
    required int durakId,
    required int gorselId,
  }) async {
    await _send(
      () async => _dio.delete(
        '/uye/rotalar/$id/mekan/gorsel',
        data: {'durak_id': durakId, 'gorsel_id': gorselId},
        options: await _uyeAuth(),
      ),
    );
  }

  /// `POST /uye/rotalar/{id}/mekan/urun-gorsel` — durakta seçili bir yemeğe
  /// (ürüne) fotoğraf yükle (rota-yemek-gorsel.md). Ürün başına tek foto;
  /// yeni yükleme öncekini değiştirir. [base64] data URI/çıplak base64. Yeni
  /// fotoğrafın tam URL'ini döner.
  Future<String> urunGorselYukle(
    int id, {
    required int durakId,
    required int qrId,
    required String base64,
  }) async {
    final res = await _post('/uye/rotalar/$id/mekan/urun-gorsel', {
      'durak_id': durakId,
      'qr_id': qrId,
      'gorsel': base64,
    });
    final d = res is Map ? res : const {};
    return (d['foto'] as String?) ?? '';
  }

  /// `DELETE /uye/rotalar/{id}/mekan/urun-gorsel` — yemek fotoğrafını sil.
  Future<void> urunGorselSil(
    int id, {
    required int durakId,
    required int qrId,
  }) async {
    await _send(
      () async => _dio.delete(
        '/uye/rotalar/$id/mekan/urun-gorsel',
        data: {'durak_id': durakId, 'qr_id': qrId},
        options: await _uyeAuth(),
      ),
    );
  }

  /// `DELETE /uye/rotalar/{id}/mekan` — durak sil.
  Future<void> durakSil(int id, {required int durakId}) async {
    await _send(
      () async => _dio.delete(
        '/uye/rotalar/$id/mekan',
        data: {'durak_id': durakId},
        options: await _uyeAuth(),
      ),
    );
  }

  /// `POST /uye/rotalar/{id}/sirala` — durakları sırala (giriş gerekli).
  Future<void> sirala(int id, {required List<int> sira}) async {
    await _post('/uye/rotalar/$id/sirala', {'sira': sira});
  }

  /// `POST /uye/rotalar/{id}/kapak` — kapak görseli yükle (giriş gerekli).
  /// [base64] çıplak base64 veya `data:image/...;base64,...`. Yeni kapak
  /// görselinin tam URL'ini döner (UYELIK_PLUS.md §6.2).
  Future<String> kapakYukle(int id, String base64) async {
    final res = await _post('/uye/rotalar/$id/kapak', {'kapak': base64});
    final d = res is Map ? res : const {};
    return (d['kapak_gorsel'] as String?) ?? '';
  }

  /// `DELETE /uye/rotalar/{id}/kapak` — kapak görselini kaldır.
  Future<void> kapakSil(int id) async {
    await _send(
      () async =>
          _dio.delete('/uye/rotalar/$id/kapak', options: await _uyeAuth()),
    );
  }

  // ---- Beğeni (SOSYAL_BEGENI_TAKIP.md §1) — giriş gerekir, Plus GEREKMEZ ----

  /// `POST /uye/rotalar/{id}/begen` — rotayı beğen (idempotent). Güncel
  /// `begendim` + `begeni_sayisi` döner. Giriş yoksa [AuthException],
  /// gizli/başkası rotasında 403 → [RotaException].
  Future<({bool begendim, int begeniSayisi})> begen(int id) async {
    final token = await _requireUyeToken();
    final res = await _dio.post(
      '/uye/rotalar/$id/begen',
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );
    return _parseBegeni(res);
  }

  /// `DELETE /uye/rotalar/{id}/begen` — beğeniyi kaldır.
  Future<({bool begendim, int begeniSayisi})> begeniKaldir(int id) async {
    final token = await _requireUyeToken();
    final res = await _dio.delete(
      '/uye/rotalar/$id/begen',
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );
    return _parseBegeni(res);
  }

  /// `GET /uye/rotalar/takip-akisi` — takip edilenlerin herkese açık rotaları,
  /// en yeni üstte. Giriş yoksa boş döner (UI giriş kapısı gösterir).
  Future<({List<GeziRota> items, bool hasMore, int? nextPage, int total})>
  takipAkisi({int page = 1, int limit = 20}) async {
    const empty = (
      items: <GeziRota>[],
      hasMore: false,
      nextPage: null,
      total: 0,
    );
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) return empty;
    try {
      final res = await _dio.get(
        '/uye/rotalar/takip-akisi',
        queryParameters: {'page': page, 'limit': limit},
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return empty;
      final data = body['data'];
      final list = (data is List)
          ? data
                .whereType<Map<String, dynamic>>()
                .map((j) => GeziRota.fromJson(j, host: kApiHost))
                .where((r) => r.id > 0)
                .toList()
          : <GeziRota>[];
      final meta = (body['meta'] as Map?) ?? const {};
      return (
        items: list,
        hasMore: meta['has_more'] == true,
        nextPage: (meta['next_page'] as num?)?.toInt(),
        total: (meta['total'] as num?)?.toInt() ?? list.length,
      );
    } catch (_) {
      return empty;
    }
  }

  Future<String> _requireUyeToken() async {
    final t = await Api.instance.uyeToken;
    if (t == null || t.isEmpty) {
      throw AuthException('Bu işlem için giriş yapmalısın.');
    }
    return t;
  }

  ({bool begendim, int begeniSayisi}) _parseBegeni(Response res) {
    final body = res.data;
    if (body is Map && body['success'] == true) {
      final d = body['data'];
      if (d is Map) {
        return (
          begendim: d['begendim'] == true,
          begeniSayisi: (d['begeni_sayisi'] as num?)?.toInt() ?? 0,
        );
      }
    }
    throw RotaException(_rotaMessage(body) ?? 'Beğeni güncellenemedi.');
  }

  // ---- Yardımcılar ----------------------------------------------------------

  /// Üye token'lı POST; başarıda `data`'yı döner. Giriş yoksa
  /// [PlusRequiredException] (`girisGerekli`), diğer hatalarda [RotaException].
  Future<dynamic> _post(String path, Map<String, dynamic> data) async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) {
      throw PlusRequiredException(
        'Bu işlem için giriş yapmalısın.',
        girisGerekli: true,
      );
    }
    try {
      final res = await _dio.post(
        path,
        data: data,
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      final body = res.data;
      // Gezi rotaları artık Plus istemiyor: 403 yalnız yetki hatasıdır
      // (ör. başkasının rotası); paywall açılmaz, mesaj gösterilir.
      if (res.statusCode == 403) {
        throw RotaException(
          _rotaMessage(body) ?? 'Bu işlem için yetkin yok.',
        );
      }
      if (body is! Map || body['success'] != true) {
        throw RotaException(_rotaMessage(body) ?? 'İşlem tamamlanamadı.');
      }
      return body['data'];
    } on PlusRequiredException {
      rethrow;
    } on RotaException {
      rethrow;
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) {
        throw RotaException(
          _rotaMessage(e.response?.data) ?? 'Bu işlem için yetkin yok.',
        );
      }
      throw RotaException(
        _rotaMessage(e.response?.data) ??
            'Sunucuya ulaşılamadı. Lütfen tekrar dene.',
      );
    }
  }

  /// Üye token'lı isteği çalıştırır (DELETE gibi); zarf/403 kontrolü yapar.
  Future<void> _send(Future<Response> Function() run) async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) {
      throw PlusRequiredException(
        'Bu işlem için giriş yapmalısın.',
        girisGerekli: true,
      );
    }
    try {
      final res = await run();
      final body = res.data;
      // Gezi rotaları artık Plus istemiyor: 403 yalnız yetki hatasıdır
      // (ör. başkasının rotası); paywall açılmaz, mesaj gösterilir.
      if (res.statusCode == 403) {
        throw RotaException(
          _rotaMessage(body) ?? 'Bu işlem için yetkin yok.',
        );
      }
      if (body is! Map || body['success'] != true) {
        throw RotaException(_rotaMessage(body) ?? 'İşlem tamamlanamadı.');
      }
    } on PlusRequiredException {
      rethrow;
    } on RotaException {
      rethrow;
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) {
        throw RotaException(
          _rotaMessage(e.response?.data) ?? 'Bu işlem için yetkin yok.',
        );
      }
      throw RotaException(
        _rotaMessage(e.response?.data) ??
            'Sunucuya ulaşılamadı. Lütfen tekrar dene.',
      );
    }
  }

  /// [_send] gibi ama başarıda yanıt zarfının `data`'sını döner (ör. silme
  /// yanıtındaki güncel sayı).
  Future<dynamic> _sendData(Future<Response> Function() run) async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) {
      throw PlusRequiredException(
        'Bu işlem için giriş yapmalısın.',
        girisGerekli: true,
      );
    }
    try {
      final res = await run();
      final body = res.data;
      // Gezi rotaları artık Plus istemiyor: 403 yalnız yetki hatasıdır
      // (ör. başkasının rotası); paywall açılmaz, mesaj gösterilir.
      if (res.statusCode == 403) {
        throw RotaException(
          _rotaMessage(body) ?? 'Bu işlem için yetkin yok.',
        );
      }
      if (body is! Map || body['success'] != true) {
        throw RotaException(_rotaMessage(body) ?? 'İşlem tamamlanamadı.');
      }
      return body['data'];
    } on PlusRequiredException {
      rethrow;
    } on RotaException {
      rethrow;
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) {
        throw RotaException(
          _rotaMessage(e.response?.data) ?? 'Bu işlem için yetkin yok.',
        );
      }
      throw RotaException(
        _rotaMessage(e.response?.data) ??
            'Sunucuya ulaşılamadı. Lütfen tekrar dene.',
      );
    }
  }

  Future<Options?> _uyeAuth() async {
    final token = await Api.instance.uyeToken;
    if (token == null || token.isEmpty) return null;
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  String? _rotaMessage(dynamic body) {
    if (body is! Map) return null;
    final err = body['error'];
    if (err is! Map) return null;
    final msg = err['message'];
    return (msg is String && msg.trim().isNotEmpty) ? msg : null;
  }

}

/// Takip (üye) — `/uye/takip*` (SOSYAL_BEGENI_TAKIP.md §2). Giriş gerekir,
/// Plus gerekmez. Kimlik üye token'ıyla gönderilir.
class TakipRepository {
  TakipRepository._();
  static final TakipRepository instance = TakipRepository._();

  Dio get _dio => Api.instance.dio;

  /// `POST /uye/takip` `{uye_id}` — takip et. Güncel `takip_ediyorum` +
  /// `takipci_sayisi` döner. Giriş yoksa [AuthException]; kendini takip (422)
  /// / bulunamadı (404) → [AuthException] (sunucu mesajıyla).
  Future<({bool takipEdiyorum, int takipciSayisi})> takipEt(int uyeId) async {
    final token = await _requireToken();
    final res = await _dio.post(
      '/uye/takip',
      data: {'uye_id': uyeId},
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );
    return _parseTakip(res);
  }

  /// `DELETE /uye/takip` `{uye_id}` — takibi bırak.
  Future<({bool takipEdiyorum, int takipciSayisi})> takipBirak(
    int uyeId,
  ) async {
    final token = await _requireToken();
    final res = await _dio.delete(
      '/uye/takip',
      data: {'uye_id': uyeId},
      options: Options(headers: {'Authorization': 'Bearer $token'}),
    );
    return _parseTakip(res);
  }

  /// `GET /uye/takip/edilenler` — [uyeId]'nin (yoksa giriş yapan üyenin) takip
  /// ETTİĞİ kişiler.
  Future<({List<TakipUye> items, bool hasMore, int? nextPage, int total})>
  edilenler({int? uyeId, int page = 1, int limit = 20}) =>
      _liste('/uye/takip/edilenler', uyeId: uyeId, page: page, limit: limit);

  /// `GET /uye/takip/edenler` — [uyeId]'nin (yoksa giriş yapan üyenin)
  /// takipçileri.
  Future<({List<TakipUye> items, bool hasMore, int? nextPage, int total})>
  edenler({int? uyeId, int page = 1, int limit = 20}) =>
      _liste('/uye/takip/edenler', uyeId: uyeId, page: page, limit: limit);

  Future<({List<TakipUye> items, bool hasMore, int? nextPage, int total})>
  _liste(String path, {int? uyeId, int page = 1, int limit = 20}) async {
    const empty = (
      items: <TakipUye>[],
      hasMore: false,
      nextPage: null,
      total: 0,
    );
    final token = await Api.instance.uyeToken;
    try {
      final res = await _dio.get(
        path,
        queryParameters: {
          if (uyeId != null && uyeId > 0) 'uye_id': uyeId,
          'page': page,
          'limit': limit,
        },
        options: (token != null && token.isNotEmpty)
            ? Options(headers: {'Authorization': 'Bearer $token'})
            : null,
      );
      final body = res.data;
      if (body is! Map || body['success'] != true) return empty;
      final data = body['data'];
      final list = (data is List)
          ? data
                .whereType<Map<String, dynamic>>()
                .map((j) => TakipUye.fromJson(j, host: kApiHost))
                .where((u) => u.uyeId > 0)
                .toList()
          : <TakipUye>[];
      final meta = (body['meta'] as Map?) ?? const {};
      return (
        items: list,
        hasMore: meta['has_more'] == true,
        nextPage: (meta['next_page'] as num?)?.toInt(),
        total: (meta['total'] as num?)?.toInt() ?? list.length,
      );
    } catch (_) {
      return empty;
    }
  }

  Future<String> _requireToken() async {
    final t = await Api.instance.uyeToken;
    if (t == null || t.isEmpty) {
      throw AuthException('Bu işlem için giriş yapmalısın.');
    }
    return t;
  }

  ({bool takipEdiyorum, int takipciSayisi}) _parseTakip(Response res) {
    final body = res.data;
    if (body is Map && body['success'] == true) {
      final d = body['data'];
      if (d is Map) {
        return (
          takipEdiyorum: d['takip_ediyorum'] == true,
          takipciSayisi: (d['takipci_sayisi'] as num?)?.toInt() ?? 0,
        );
      }
    }
    // 422/404 gibi durumlarda sunucu mesajını yükselt.
    final err = (body is Map ? body['error'] : null);
    final msg = (err is Map ? err['message'] : null);
    throw AuthException(
      (msg is String && msg.trim().isNotEmpty) ? msg : 'Takip güncellenemedi.',
    );
  }
}
