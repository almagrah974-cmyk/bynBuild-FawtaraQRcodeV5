import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:barcode_widget/barcode_widget.dart';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/material.dart' as mt show Text;
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'notifications.dart';
import 'settings.dart';
import 'strings_en.dart';

final themeMode = ValueNotifier<ThemeMode>(ThemeMode.system);
final hideBal = ValueNotifier<bool>(false);

// ───────────────────────── الإعدادات (من lib/settings.dart) ─────────────────────────

final Map<String, String> _kv = {};
final List<List<String>> _kPay = [];
bool _kvReady = false;

void _initSettings() {
  if (_kvReady) return;
  _kvReady = true;
  for (final raw in kSettingsText.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final i = line.indexOf('=');
    if (i < 1) continue;
    final k = line.substring(0, i).trim().toLowerCase();
    final v = line.substring(i + 1).trim();
    if (k == 'pay') {
      final parts = v.split('|').map((e) => e.trim()).toList();
      if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
        _kPay.add(parts.length > 2 && parts[2].isNotEmpty
            ? [parts[0], parts[1], parts[2]]
            : [parts[0], parts[1]]);
      }
    } else if (v.isNotEmpty) {
      _kv[k] = v;
    }
  }
}

String _setting(String k) {
  _initSettings();
  return _kv[k] ?? '';
}

String get kServer => _setting('server');
String get kServerAlt => _setting('server2');
String get kConfigUrl => _setting('config_url');
String get kNetworkId => _setting('network_id');
String get kAdminPin => _setting('admin_pin');
String get kCurrency => _setting('currency');
String get kCurrencyEn => _setting('currency_en');
String get kPayCountryCode => _setting('country_code');
String get kPayWhatsapp => _setting('pay_whatsapp');
String get kPayNote => _setting('pay_note').isNotEmpty
    ? _setting('pay_note')
    : 'حوّل المبلغ لإحدى الطرق التالية ثم أرسل الإيصال عبر واتساب ليتم شحن رصيدك.';
List<List<String>> get kPayMethods {
  _initSettings();
  return _kPay;
}

// ───────────────────────── اللغة / Language ─────────────────────────

final appLang = ValueNotifier<String>('ar');
bool get isEn => appLang.value == 'en';

Future<void> toggleLang() async {
  appLang.value = appLang.value == 'ar' ? 'en' : 'ar';
  try {
    final p = await SharedPreferences.getInstance();
    await p.setString('lang', appLang.value);
  } catch (_) {}
}

final RegExp _arabicRe = RegExp('[\u0600-\u06FF]');

class _Pat {
  final RegExp re;
  final String en;
  final int weight;
  _Pat(this.re, this.en, this.weight);
}

List<_Pat>? _patCache;

List<_Pat> _buildPats() {
  final out = <_Pat>[];
  kEn.forEach((ar, en) {
    if (!ar.contains('{}')) return;
    final parts = ar.split('{}');
    final src = '^${parts.map(RegExp.escape).join('(.*?)')}\$';
    out.add(_Pat(RegExp(src, dotAll: true), en, parts.join().length));
  });
  out.sort((a, b) => b.weight.compareTo(a.weight));
  return out;
}

/// يترجم النص العربي إلى الإنجليزية عند اختيار الإنجليزية، ويتركه كما هو بالعربية.
String tr(String s) {
  if (appLang.value != 'en' || s.isEmpty || !_arabicRe.hasMatch(s)) return s;
  final ex = kEn[s];
  if (ex != null) return ex;
  final trimmed = s.trim();
  if (trimmed != s && trimmed.isNotEmpty) {
    final e2 = kEn[trimmed];
    if (e2 != null) {
      final i = s.indexOf(trimmed);
      return s.substring(0, i) + e2 + s.substring(i + trimmed.length);
    }
  }
  _patCache ??= _buildPats();
  for (final p in _patCache!) {
    final m = p.re.firstMatch(s);
    if (m == null) continue;
    var out = p.en;
    for (var i = 1; i <= m.groupCount; i++) {
      out = out.replaceFirst('{}', tr(m.group(i) ?? ''));
    }
    return out;
  }
  return s;
}

/// قالب فيه {} تُستبدل بالقيم بعد الترجمة.
String trf(String ar, List<String> args) {
  var out = isEn ? (kEn[ar] ?? ar) : ar;
  for (final a in args) {
    out = out.replaceFirst('{}', a);
  }
  return out;
}

/// بديل لـ Text يترجم النص تلقائيًا عند تغيير اللغة.
class Text extends StatelessWidget {
  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool? softWrap;
  const Text(this.data,
      {super.key,
      this.style,
      this.textAlign,
      this.textDirection,
      this.maxLines,
      this.overflow,
      this.softWrap});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: appLang,
      builder: (c, _, __) => mt.Text(tr(data),
          style: style,
          textAlign: textAlign,
          textDirection: textDirection,
          maxLines: maxLines,
          overflow: overflow,
          softWrap: softWrap),
    );
  }
}

Future<void> toggleHideBal() async {
  hideBal.value = !hideBal.value;
  try {
    final p = await SharedPreferences.getInstance();
    await p.setBool('hide_bal', hideBal.value);
  } catch (_) {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final p = await SharedPreferences.getInstance();
    RCfg.applyRaw(p.getString('rcfg'));
    hideBal.value = p.getBool('hide_bal') ?? false;
    appLang.value = p.getString('lang') == 'en' ? 'en' : 'ar';
    await Inbox.refreshBadge();
    final m = p.getString('theme');
    themeMode.value =
        m == 'dark' ? ThemeMode.dark : (m == 'light' ? ThemeMode.light : ThemeMode.system);
  } catch (_) {}
  Bg.register();
  runApp(const App());
}

Future<void> toggleTheme(BuildContext c) async {
  final dark = Theme.of(c).brightness == Brightness.dark;
  themeMode.value = dark ? ThemeMode.light : ThemeMode.dark;
  try {
    final p = await SharedPreferences.getInstance();
    await p.setString('theme', dark ? 'light' : 'dark');
  } catch (_) {}
}

// ───────────────────────── API ─────────────────────────

class ApiException implements Exception {
  final String msg;
  ApiException(this.msg);
  @override
  String toString() => msg;
}

/// تشفير الحمولة بنفس طريقة CryptoJS (EVP + AES-256-CBC) المستخدمة في SAS4.
String encryptPayload(Map<String, dynamic> data) {
  final pass = utf8.encode('abcdefghijuklmno0123456789012345');
  final salt = List<int>.filled(8, 0);
  var salted = <int>[];
  var dx = <int>[];
  while (salted.length < 48) {
    dx = md5.convert([...dx, ...pass, ...salt]).bytes;
    salted = [...salted, ...dx];
  }
  final key = enc.Key(Uint8List.fromList(salted.sublist(0, 32)));
  final iv = enc.IV(Uint8List.fromList(salted.sublist(32, 48)));
  final aes = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
  final ct = aes.encryptBytes(utf8.encode(jsonEncode(data)), iv: iv).bytes;
  return base64.encode([...utf8.encode('Salted__'), ...salt, ...ct]);
}

class Api {
  String base = '';
  String? token;
  String password = '';
  String username = '';

  static String normalize(String s) {
    s = s.trim();
    if (s.isEmpty) return s;
    if (!s.startsWith('http://') && !s.startsWith('https://')) s = 'http://$s';
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Uri _u(String route) => Uri.parse('$base/user/api/index.php/api/$route');

  Map<String, String> get _h => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      };

  static String? msgOf(dynamic j) => _msg(j);

  static String? _msg(dynamic j) {
    if (j is Map) {
      for (final k in ['message', 'msg', 'error']) {
        final v = j[k];
        if (v is String && v.isNotEmpty) return arMsg(v);
      }
    }
    return null;
  }

  Future<bool> _failover() async {
    final nb = await ServerConfig.failover(base);
    if (nb == null || nb == base) return false;
    base = nb;
    return true;
  }

  Future<Map<String, dynamic>> _send(Future<http.Response> Function() f,
      {bool retry = true}) async {
    try {
      final r = await f().timeout(const Duration(seconds: 20));
      dynamic j;
      try {
        j = jsonDecode(utf8.decode(r.bodyBytes));
      } catch (_) {
        j = null;
      }
      if (r.statusCode == 401 || r.statusCode == 403) {
        throw ApiException(_msg(j) ?? 'انتهت جلسة الدخول أو بيانات الحساب غير صحيحة. سجّل الدخول من جديد.');
      }
      if (r.statusCode < 200 || r.statusCode >= 300) {
        throw ApiException(_msg(j) ??
            trf('الخادم لا يستجيب بشكل صحيح الآن (رمز الخطأ {}). حاول بعد قليل، وإن استمر الخطأ تواصل مع مزوّد الخدمة.', ['${r.statusCode}']));
      }
      if (j is Map) {
        final m = Map<String, dynamic>.from(j);
        final st = m['status'];
        if (st is num && st >= 400) {
          throw ApiException(_msg(m) ?? trf('تعذر إكمال العملية (رمز {}). حاول مرة أخرى.', ['$st']));
        }
        return m;
      }
      return {'data': j};
    } on ApiException {
      rethrow;
    } on TimeoutException {
      if (retry && await _failover()) return _send(f, retry: false);
      throw ApiException('استغرق الاتصال وقتًا أطول من المعتاد. تحقق من قوة الإشارة وحاول مرة أخرى.');
    } on SocketException {
      if (retry && await _failover()) return _send(f, retry: false);
      throw ApiException('تعذر الاتصال بالشبكة. تأكد من اتصالك بالإنترنت (واي فاي أو بيانات الجوال) ثم حاول مرة أخرى.');
    } on HandshakeException {
      throw ApiException('تعذر إنشاء اتصال آمن بالخادم. تواصل مع مزوّد الخدمة.');
    } on FormatException {
      throw ApiException('إعدادات الاتصال غير صحيحة. تواصل مع مزوّد الخدمة.');
    } on http.ClientException {
      if (retry && await _failover()) return _send(f, retry: false);
      throw ApiException('تعذر الاتصال بالشبكة. تأكد من اتصالك بالإنترنت (واي فاي أو بيانات الجوال) ثم حاول مرة أخرى.');
    }
  }

  Future<Map<String, dynamic>> post(String route, Map<String, dynamic> body) =>
      _send(() => http.post(_u(route),
          headers: _h, body: jsonEncode({'payload': encryptPayload(body)})));

  Future<Map<String, dynamic>> get(String route) =>
      _send(() => http.get(_u(route), headers: _h));

  Future<void> login(String user, String pass) async {
    token = null;
    password = pass;
    username = user;
    final j = await post('auth/login', {'username': user, 'password': pass});
    final d = j['data'];
    final t = j['token'] ??
        j['access_token'] ??
        (d is Map ? (d['token'] ?? d['access_token']) : null);
    if (t is! String || t.isEmpty) {
      final m = _msg(j);
      throw ApiException(
          (m == null || j['status'] == -1) ? RCfg.t('login_wrong', 'اسم المستخدم أو كلمة المرور غير صحيحة. تأكد من كتابتهما كما هما في بيانات اشتراكك.') : m);
    }
    token = t;
  }
}

final api = Api();

/// يحوّل رسائل السيرفر الإنجليزية إلى العربية (والرسائل العربية تبقى كما هي).
String arMsg(String raw) {
  final m = raw.trim();
  if (m.isEmpty) return 'حدث خطأ غير متوقع. حاول مرة أخرى.';
  final l0 = m.toLowerCase();
  for (final e in RCfg.msgs.entries) {
    if (e.key.length > 2 && l0.contains(e.key)) return e.value;
  }
  if (RegExp('[\u0600-\u06FF]').hasMatch(m)) return m;
  final l = l0;
  bool has(List<String> ks) => ks.any((k) => l.contains(k));
  if (has(['rsp_invalid_password', 'invalid password', 'invalide password', 'wrong password', 'incorrect password'])) {
    return 'كلمة المرور غير صحيحة. تأكد منها وحاول مرة أخرى.';
  }
  if (has(['rsp_insufficient_balance', 'insufficient', 'not enough balance', 'low balance'])) {
    return 'رصيدك غير كافٍ لإتمام هذه العملية. اشحن رصيدك ثم حاول مرة أخرى.';
  }
  if (has(['rsp_service_change_user_active', 'service change', 'still active'])) {
    return 'لا يمكن تغيير الباقة الآن لأن اشتراكك الحالي لا يزال فعّالًا. يمكنك تغييرها بعد انتهائه.';
  }
  if (has(['used card', 'card used', 'already used', 'card is used'])) {
    return 'هذا الكرت مستخدم من قبل ولا يمكن استعماله مرة أخرى.';
  }
  if (has(['suspended', 'card expired', 'expired card'])) {
    return 'هذا الكرت منتهي الصلاحية أو موقوف. تواصل مع مزوّد الخدمة.';
  }
  if (has(['card not found', 'wrong card', 'invalid card', 'no card', 'card number', 'card does not exist'])) {
    return 'رقم الكرت غير صحيح أو غير موجود. تأكد من كتابة الرقم كاملًا بدون مسافات.';
  }
  if (has(['wrong username', 'invalid login', 'invalid credentials', 'wrong user', 'bad credentials', 'user not found', 'username or password', 'login information'])) {
    return 'اسم المستخدم أو كلمة المرور غير صحيحة. تأكد من كتابتهما كما هما في بيانات اشتراكك.';
  }
  if (has(['out of date', 'service is expired', 'expired service', 'service expired'])) {
    return 'باقة الإنترنت منتهية. جدّد اشتراكك أو اشحن كرتًا لاستعادة الخدمة.';
  }
  if (has(['unauthenticated', 'unauthorized', 'token', 'jwt', 'session expired'])) {
    return 'انتهت جلسة الدخول. سجّل الدخول من جديد.';
  }
  if (has(['too many', 'throttle', 'rate limit'])) {
    return 'تم إرسال محاولات كثيرة. انتظر دقيقة ثم حاول من جديد.';
  }
  if (has(['disabled', 'blocked', 'banned', 'locked', 'inactive'])) {
    return 'حسابك معطّل حاليًا. تواصل مع مزوّد الخدمة لإعادة تفعيله.';
  }
  if (has(['permission', 'not allowed', 'forbidden', 'denied'])) {
    return 'ليس لديك صلاحية لتنفيذ هذه العملية. تواصل مع مزوّد الخدمة.';
  }
  if (has(['not found', 'does not exist', 'no such'])) {
    return 'لم نجد ما طلبته. حدّث الصفحة وحاول مرة أخرى.';
  }
  if (has(['timeout', 'timed out'])) {
    return 'استغرق الاتصال وقتًا أطول من المعتاد. تحقق من قوة الإشارة وحاول مرة أخرى.';
  }
  if (has(['server error', 'internal', '500', 'bad gateway', 'unavailable', 'maintenance'])) {
    return 'حدث خطأ في الخادم. حاول بعد قليل، وإن استمر الخطأ تواصل مع مزوّد الخدمة.';
  }
  if (has(['something went wrong'])) return 'حدث خطأ غير متوقع. حاول مرة أخرى.';
  if (has(['invalid', 'required', 'validation', 'must'])) {
    return 'بعض البيانات المدخلة غير صحيحة. راجعها وحاول مرة أخرى.';
  }
  return 'تعذر إكمال العملية. حاول مرة أخرى، وإن استمر الخطأ تواصل مع مزوّد الخدمة.';
}

/// الاسم الافتراضي للعملة إن لم يُكتشف من نظام SAS ولم يُضبط في ملف الإعداد البعيد.
const String kDefaultCurrency = '';

/// العملة: (ضبط المدير) ثم (ملف الإعداد البعيد) ثم (المكتشفة من ردود SAS) ثم الافتراضية.
class Cur {
  static String override = '';
  static String remote = '';
  static String detected = '';

  static String get symbol {
    if (override.isNotEmpty) return override;
    if (remote.isNotEmpty) return remote;
    final cfg = (isEn && kCurrencyEn.isNotEmpty) ? kCurrencyEn : kCurrency;
    if (cfg.isNotEmpty) return cfg;
    return detected.isNotEmpty ? detected : kDefaultCurrency;
  }

  static const _keys = [
    'pound_ar',
    'currency_symbol',
    'currency_ar',
    'currency',
    'currency_name',
    'currency_code',
    'pound',
    'pound_en',
  ];

  static String? _val(dynamic v) {
    if (v is String) {
      final t = v.trim();
      return (t.isNotEmpty && t.length <= 16) ? t : null;
    }
    if (v is Map) {
      for (final k in ['symbol', 'sign', 'name', 'ar', 'code']) {
        final r = _val(v[k]);
        if (r != null) return r;
      }
    }
    return null;
  }

  static void scan(dynamic j, [int depth = 0]) {
    if (j is! Map || depth > 2) return;
    for (final k in _keys) {
      final r = _val(j[k]);
      if (r != null) {
        detected = r;
        return;
      }
    }
    for (final v in j.values) {
      if (v is Map) {
        scan(v, depth + 1);
        if (detected.isNotEmpty) return;
      }
    }
  }

  static Future<void> setOverride(String v) async {
    final p = await SharedPreferences.getInstance();
    final c = v.trim();
    override = c;
    if (c.isEmpty) {
      await p.remove('cur_override');
    } else {
      await p.setString('cur_override', c);
    }
  }
}

/// يوحّد رقم واتساب: أرقام فقط مع رمز الدولة.
String normalizePhone(String raw) {
  var d = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (d.isEmpty) return '';
  final plus = raw.trim().startsWith('+');
  if (d.startsWith('00')) {
    d = d.substring(2);
  } else if (!plus && kPayCountryCode.isNotEmpty && !d.startsWith(kPayCountryCode)) {
    if (d.startsWith('0')) d = d.substring(1);
    d = kPayCountryCode + d;
  }
  return d;
}

/// يعرض الرقم بشكل مرتب: +967 773 281 520
String fmtPhone(String digits) {
  if (digits.isEmpty) return '';
  if (digits.length > 9) {
    final cc = digits.substring(0, digits.length - 9);
    final l = digits.substring(digits.length - 9);
    return '+$cc ${l.substring(0, 3)} ${l.substring(3, 6)} ${l.substring(6)}';
  }
  return '+$digits';
}

DateTime? parseDt(dynamic v) {
  if (v is! String || v.isEmpty) return null;
  return DateTime.tryParse(v.replaceFirst(' ', 'T'));
}

const String kCfgKey = 'Fawtara#Almajarh-2026';

/// الإعدادات البعيدة: ملف واحد تتحكم منه بالعناوين والنصوص والعروض والإعلانات والميزات.
class RCfg {
  static Map<String, dynamic> data = {};
  static List<String> servers = [];
  static Map<String, String> msgs = {};

  static Map<String, dynamic>? _decode(String raw) {
    final b = raw.trim();
    if (b.isEmpty) return null;
    try {
      if (b.startsWith('{')) {
        final j = jsonDecode(b);
        return j is Map ? Map<String, dynamic>.from(j) : null;
      }
      final bytes = base64Decode(b.replaceAll(RegExp(r'\s'), ''));
      final k = utf8.encode(kCfgKey);
      final out = Uint8List(bytes.length);
      for (var i = 0; i < bytes.length; i++) {
        out[i] = bytes[i] ^ k[i % k.length];
      }
      final j = jsonDecode(utf8.decode(out));
      return j is Map ? Map<String, dynamic>.from(j) : null;
    } catch (_) {
      if (!b.contains(' ') && !b.contains('{') && (b.contains('.') || b.contains(':'))) {
        return {'server': b.split('\n').first.trim()};
      }
      return null;
    }
  }

  static bool applyRaw(String? raw) {
    if (raw == null) return false;
    final j = _decode(raw);
    if (j == null) return false;
    // حماية: إن ضُبط kNetworkId يرفض التطبيق أي ملف إعدادات لا يحمل اسم شبكته.
    if (kNetworkId.isNotEmpty && '${j['network'] ?? ''}'.trim() != kNetworkId) return false;
    data = j;
    final list = <String>[];
    final sv = j['servers'];
    if (sv is Map) {
      for (final k in ['local', 'external']) {
        final v = sv[k];
        if (v is String && v.trim().isNotEmpty) list.add(v.trim());
      }
    } else if (sv is List) {
      for (final v in sv) {
        if (v is String && v.trim().isNotEmpty) list.add(v.trim());
      }
    }
    final one = j['server'];
    if (list.isEmpty && one is String && one.trim().isNotEmpty) list.add(one.trim());
    servers = list;
    msgs = {};
    final m = j['messages'];
    if (m is Map) {
      m.forEach((k, v) {
        if (v is String && v.trim().isNotEmpty) msgs['$k'.toLowerCase().trim()] = v.trim();
      });
    }
    final c = j['currency'];
    Cur.remote = c is String ? c.trim() : '';
    return true;
  }

  static String t(String key, String d) => msgs[key.toLowerCase()] ?? d;

  static bool flag(String k) {
    final f = data['features'];
    if (f is Map && f[k] is bool) return f[k] as bool;
    return true;
  }

  static Map<String, dynamic> get announcement => asMap(data['announcement']);
  static Map<String, dynamic> get support => asMap(data['support']);
  static bool get maintenanceOn => asMap(data['maintenance'])['on'] == true;
  static String get maintenanceMsg {
    final m = asMap(data['maintenance'])['msg'];
    return (m is String && m.trim().isNotEmpty)
        ? m.trim()
        : 'التطبيق تحت الصيانة حاليًا، يرجى المحاولة لاحقًا.';
  }

  static List<Map<String, dynamic>> get offers {
    final now = DateTime.now();
    return asList(data['offers']).where((o) {
      if (o['active'] == false) return false;
      final u = parseDt(o['until']);
      if (u != null && u.add(const Duration(days: 1)).isBefore(now)) return false;
      return '${o['title'] ?? ''}${o['body'] ?? ''}'.trim().isNotEmpty;
    }).toList();
  }
}

/// يحدد عنوان السيرفر: (إعداد المدير على الجهاز) ثم (عناوين الملف البعيد: محلي ثم خارجي)
/// ثم kServer ثم ما أدخله العميل يدويًا. ويجرّب العناوين ويختار أول عنوان يعمل.
class ServerConfig {
  static String server = '';
  static List<String> candidates = [];
  static bool get managed =>
      kServer.isNotEmpty || kServerAlt.isNotEmpty || kConfigUrl.isNotEmpty;

  static String _clean(String s) {
    s = s.trim();
    return (s.contains(' ') || s.contains('\n')) ? '' : s;
  }

  static Future<bool> _reach(String base) async {
    try {
      await http
          .get(Uri.parse('$base/user/api/index.php/api/resources/logo'))
          .timeout(const Duration(milliseconds: 2500));
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    Cur.override = (p.getString('cur_override') ?? '').trim();
    RCfg.applyRaw(p.getString('rcfg'));
    if (kConfigUrl.isNotEmpty) {
      try {
        final r = await http.get(Uri.parse(kConfigUrl)).timeout(const Duration(seconds: 6));
        if (r.statusCode == 200) {
          final body = utf8.decode(r.bodyBytes);
          if (RCfg.applyRaw(body)) await p.setString('rcfg', body);
        }
      } catch (_) {}
    }
    final ov = _clean(p.getString('srv_override') ?? '');
    final list = <String>[];
    if (ov.isNotEmpty) {
      list.add(ov);
    } else {
      list.addAll(RCfg.servers);
      final k = _clean(kServer);
      if (k.isNotEmpty) list.add(k);
      final k2 = _clean(kServerAlt);
      if (k2.isNotEmpty) list.add(k2);
      if (list.isEmpty) {
        final m = _clean(p.getString('srv') ?? '');
        if (m.isNotEmpty) list.add(m);
      }
    }
    final norm = <String>[];
    for (final x in list) {
      final n = Api.normalize(_clean(x));
      if (n.isNotEmpty && !norm.contains(n)) norm.add(n);
    }
    candidates = norm;
    server = await _pick();
  }

  static Future<String> _pick() async {
    if (candidates.isEmpty) return '';
    if (candidates.length == 1) return candidates.first;
    for (final c in candidates) {
      if (await _reach(c)) return c;
    }
    return candidates.first;
  }

  static Future<String?> failover(String current) async {
    for (final c in candidates) {
      if (c != current && await _reach(c)) {
        server = c;
        return c;
      }
    }
    return null;
  }

  static Future<void> setOverride(String v) async {
    final p = await SharedPreferences.getInstance();
    if (_clean(v).isEmpty) {
      await p.remove('srv_override');
    } else {
      await p.setString('srv_override', _clean(v));
    }
    await init();
  }

  static Future<void> setManual(String v) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('srv', Api.normalize(v));
    if (!managed) server = Api.normalize(v);
  }
}

// ───────────────────────── Helpers ─────────────────────────

num? toNum(dynamic v) => v is num ? v : (v == null ? null : num.tryParse('$v'));

String fmtBytes(num? b) {
  if (b == null) return '—';
  if (b == 0) return '0';
  var v = b.toDouble();
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i < 2 ? 0 : 1)} ${u[i]}';
}

String fmtMega(dynamic m) {
  final n = toNum(m);
  return n == null ? '—' : fmtBytes(n * 1048576);
}

String uuid4() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

String s(dynamic v) => (v == null || '$v'.trim().isEmpty) ? '—' : '$v';

Map<String, dynamic> asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

List<Map<String, dynamic>> asList(dynamic v) =>
    v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];

String durationBetween(dynamic a, dynamic b) {
  if (a is! String || b is! String) return '';
  final x = DateTime.tryParse(a.replaceFirst(' ', 'T'));
  final y = DateTime.tryParse(b.replaceFirst(' ', 'T'));
  if (x == null || y == null) return '';
  final d = y.difference(x).abs();
  final parts = <String>[];
  if (d.inDays > 0) parts.add('${d.inDays} ${tr('يوم')}');
  if (d.inHours % 24 > 0) parts.add('${d.inHours % 24} ${tr('ساعة')}');
  if (d.inMinutes % 60 > 0) parts.add('${d.inMinutes % 60} ${tr('دقيقة')}');
  return parts.join(' ');
}

String errText(Map<String, dynamic> j) {
  final m = Api.msgOf(j);
  switch (m) {
    case 'rsp_invalid_password':
      return 'كلمة المرور غير صحيحة';
    case 'rsp_insufficient_balance':
      return 'ربما ليس لديك رصيد كافٍ';
    case 'rsp_service_change_user_active':
      return 'اشتراكك لا يزال فعّالًا لذا لا يمكنك تغيير الباقة';
  }
  if (j['status'] == -5) return 'كلمة المرور غير صحيحة';
  return m ?? 'تعذر إكمال العملية. حاول مرة أخرى.';
}

// ───────────────────────── Palette & theme ─────────────────────────

const navy900 = Color(0xFF060E22);
const navy800 = Color(0xFF0B1B40);
const navy700 = Color(0xFF0F2A5E);
const gold = Color(0xFFF2B84B);
const goldDeep = Color(0xFFB57914);
const cyan = Color(0xFF22D3EE);
const mint = Color(0xFF34D399);
const amber = Color(0xFFFBBF24);
const coral = Color(0xFFFF6B6B);
const violet = Color(0xFFA78BFA);

class Pal {
  final bool dark;
  const Pal(this.dark);
  static Pal of(BuildContext c) => Pal(Theme.of(c).brightness == Brightness.dark);
  Color get bgTop => dark ? navy900 : const Color(0xFFE9EFFA);
  Color get bgBottom => dark ? navy800 : const Color(0xFFF8FAFE);
  Color get surface => dark ? Colors.white.withOpacity(0.06) : Colors.white;
  Color get solid => dark ? const Color(0xFF0F1F47) : Colors.white;
  Color get border => dark ? Colors.white.withOpacity(0.10) : const Color(0xFFDDE5F2);
  Color get text => dark ? Colors.white : const Color(0xFF0B1B3A);
  Color get sub => dark ? Colors.white.withOpacity(0.62) : const Color(0xFF5B6B8A);
  Color get accent => dark ? gold : const Color(0xFFB8821A);
  Color get onAccent => dark ? navy900 : Colors.white;
  Color get danger => dark ? coral : const Color(0xFFD92D3A);
}

LinearGradient accentGrad(Pal p, {bool vertical = false}) => LinearGradient(
      begin: vertical ? Alignment.topCenter : Alignment.topRight,
      end: vertical ? Alignment.bottomCenter : Alignment.bottomLeft,
      colors: p.dark
          ? const [Color(0xFFF9DC85), gold]
          : const [navy700, Color(0xFF1B4DA8)],
    );

ThemeData buildTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final p = Pal(dark);
  final cs = ColorScheme.fromSeed(seedColor: navy700, brightness: b).copyWith(
    primary: dark ? gold : navy700,
    onPrimary: dark ? navy900 : Colors.white,
    primaryContainer: dark ? gold.withOpacity(0.18) : const Color(0xFFDCE6FA),
    onPrimaryContainer: dark ? gold : navy700,
    secondary: cyan,
    secondaryContainer: dark ? gold.withOpacity(0.16) : const Color(0xFFDCE6FA),
    onSecondaryContainer: dark ? gold : navy700,
    surface: p.solid,
    onSurface: p.text,
    error: p.danger,
    outline: p.sub,
    outlineVariant: p.border,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: cs);
  final field = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: p.border));
  return base.copyWith(
    textTheme: GoogleFonts.cairoTextTheme(base.textTheme)
        .apply(fontSizeFactor: 1.06, bodyColor: p.text, displayColor: p.text),
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: p.solid,
    appBarTheme: AppBarTheme(
      centerTitle: false,
      elevation: 0,
      scrolledUnderElevation: 0,
      backgroundColor: Colors.transparent,
      foregroundColor: p.text,
      titleTextStyle:
          GoogleFonts.cairo(fontSize: 20, fontWeight: FontWeight.w800, color: p.text),
    ),
    cardTheme: CardTheme(
      elevation: 0,
      color: p.surface,
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: p.border),
      ),
    ),
    dialogTheme: DialogTheme(
      backgroundColor: p.solid,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: p.border),
      ),
      titleTextStyle: GoogleFonts.cairo(fontSize: 19, fontWeight: FontWeight.w800, color: p.text),
      contentTextStyle: GoogleFonts.cairo(fontSize: 14.5, color: p.sub, height: 1.6),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface,
      border: field,
      enabledBorder: field,
      disabledBorder: field,
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: cs.primary, width: 1.8)),
      labelStyle: TextStyle(color: p.sub),
      hintStyle: TextStyle(color: p.sub.withOpacity(0.6)),
      prefixIconColor: p.sub,
      suffixIconColor: p.sub,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: cs.primary,
        foregroundColor: cs.onPrimary,
        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: GoogleFonts.cairo(fontWeight: FontWeight.w800, fontSize: 15),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.text,
        side: BorderSide(color: p.border),
        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: GoogleFonts.cairo(fontWeight: FontWeight.w700, fontSize: 15),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.accent,
        textStyle: GoogleFonts.cairo(fontWeight: FontWeight.w700),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: cs.primary,
      linearTrackColor: p.border,
      circularTrackColor: Colors.transparent,
    ),
    dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      side: BorderSide(color: p.sub),
    ),
  );
}

// ───────────────────────── Shared widgets ─────────────────────────

class PageBg extends StatelessWidget {
  final Widget child;
  const PageBg({super.key, required this.child});

  Widget _orb(Color c, double o, double size) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [c.withOpacity(o), c.withOpacity(0)]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [p.bgTop, p.bgBottom]),
      ),
      child: Stack(children: [
        Positioned(top: -90, right: -70, child: _orb(gold, p.dark ? 0.16 : 0.20, 280)),
        Positioned(bottom: 140, left: -110, child: _orb(cyan, p.dark ? 0.12 : 0.15, 300)),
        Positioned.fill(child: child),
      ]),
    );
  }
}

class IconBadge extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;
  const IconBadge(this.icon, {super.key, this.color, this.size = 42});

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    final fg = ThemeData.estimateBrightnessForColor(c) == Brightness.dark
        ? Colors.white
        : navy900;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color.lerp(c, Colors.white, 0.28)!, c],
        ),
        boxShadow: [BoxShadow(color: c.withOpacity(0.35), blurRadius: size / 3, offset: Offset(0, size / 10))],
      ),
      child: Icon(icon, color: fg, size: size * 0.5),
    );
  }
}

Widget pill(String t, {Color? bg, Color? fg}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
      child: Text(t, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w700)),
    );

class AlertData {
  final String level; // ok | info | warn | danger
  final IconData icon;
  final String title, msg;
  const AlertData(this.level, this.icon, this.title, this.msg);
}

Color alertColor(String level, Pal p) {
  switch (level) {
    case 'ok':
      return mint;
    case 'info':
      return cyan;
    case 'warn':
      return p.dark ? amber : const Color(0xFFD97706);
    default:
      return p.danger;
  }
}

class AlertBanner extends StatelessWidget {
  final AlertData a;
  const AlertBanner(this.a, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final col = alertColor(a.level, p);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: col.withOpacity(p.dark ? 0.11 : 0.09),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: col.withOpacity(0.38)),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 5, color: col),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                IconBadge(a.icon, color: col, size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.title,
                        style: TextStyle(
                            color: p.text, fontWeight: FontWeight.w800, fontSize: 14.5)),
                    const SizedBox(height: 2),
                    Text(a.msg, style: TextStyle(color: p.sub, fontSize: 13, height: 1.55)),
                  ]),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

Widget banner(BuildContext c, bool ok, String m) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: AlertBanner(AlertData(
          ok ? 'ok' : 'danger',
          ok ? Icons.check_circle_rounded : Icons.error_rounded,
          ok ? 'تمت العملية بنجاح' : 'تعذر إتمام العملية',
          m)),
    );

Widget errCard(BuildContext c, String m) => banner(c, false, m);

void toast(BuildContext c, String m, {bool ok = true}) {
  final p = Pal.of(c);
  ScaffoldMessenger.of(c)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      backgroundColor: p.dark ? const Color(0xFF16295A) : navy700,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      content: Row(children: [
        Icon(ok ? Icons.check_circle_rounded : Icons.error_rounded, color: ok ? mint : coral),
        const SizedBox(width: 10),
        Expanded(
            child: Text(m,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600))),
      ]),
    ));
}

Future<bool> confirm(BuildContext c, String title, String body,
    {IconData icon = Icons.help_outline_rounded, String yes = 'تأكيد'}) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (d) => AlertDialog(
      icon: IconBadge(icon, size: 56),
      title: Text(title, textAlign: TextAlign.center),
      content: Text(body, textAlign: TextAlign.center),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(yes)),
      ],
    ),
  );
  return r == true;
}

String moneyNum(dynamic v) {
  final n = toNum(v);
  if (n == null) return s(v);
  final str = n == n.roundToDouble() ? n.toInt().toString() : n.toString();
  final neg = str.startsWith('-');
  final digits = neg ? str.substring(1) : str;
  final parts = digits.split('.');
  final buf = StringBuffer();
  for (var i = 0; i < parts[0].length; i++) {
    if (i > 0 && (parts[0].length - i) % 3 == 0) buf.write(',');
    buf.write(parts[0][i]);
  }
  return '${neg ? '-' : ''}$buf${parts.length > 1 ? '.${parts[1]}' : ''}';
}

String money(dynamic v) {
  final n = moneyNum(v);
  final c = Cur.symbol;
  return (c.isEmpty || n == '—') ? n : '$n $c';
}

String unitHintOf(String u) {
  switch (u) {
    case 'B':
      return 'بايت';
    case 'KB':
      return 'كيلوبايت';
    case 'MB':
      return 'ميجابايت';
    case 'GB':
      return 'جيجابايت';
    case 'TB':
      return 'تيرابايت';
  }
  return '';
}

List<String> splitBytes(num? b) {
  if (b == null) return ['—', ''];
  final t = fmtBytes(b);
  final i = t.lastIndexOf(' ');
  return i < 0 ? [t, ''] : [t.substring(0, i), t.substring(i + 1)];
}

/// فواتير "تفعيل المشترك برصيد الوكيل (صاحب المحل)": ليست دينًا على العميل.
bool isManagerInvoice(Map m) {
  final d = '${m['description'] ?? ''}'.toLowerCase();
  return d.contains('manager') &&
      (d.contains('activ') ||
          d.contains('renew') ||
          d.contains('extend') ||
          d.contains('balance') ||
          d.contains('change'));
}

/// نوع العملية: activate | renew | extend | change
String managerKind(Map m) {
  final d = '${m['description'] ?? ''}'.toLowerCase();
  if (d.contains('renew')) return 'renew';
  if (d.contains('extend')) return 'extend';
  if (d.contains('change')) return 'change';
  return 'activate';
}

String _nameFrom(dynamic v) {
  if (v is String) return v.trim();
  if (v is Map) {
    for (final k in ['name', 'username', 'title']) {
      final x = v[k];
      if (x is String && x.trim().isNotEmpty) return x.trim();
    }
  }
  return '';
}

Map<String, dynamic> gUser = {};

/// اسم الوكيل إن أرسله السيرفر ضمن الفاتورة أو بيانات المشترك.
String managerNameOf(Map inv, [Map? user]) {
  const keys = [
    'manager_name',
    'manager',
    'parent_name',
    'parent_username',
    'parent',
    'agent',
    'reseller',
    'created_by',
    'creator'
  ];
  for (final src in [inv, user ?? gUser]) {
    for (final k in keys) {
      final n = _nameFrom(src[k]);
      if (n.isNotEmpty) return n;
    }
  }
  return '';
}

String managerTitle(String kind) {
  switch (kind) {
    case 'renew':
      return tr('تم تجديد باقتك');
    case 'extend':
      return tr('تم تمديد باقتك');
    case 'change':
      return tr('تم تغيير باقتك');
  }
  return tr('تم تفعيل باقتك');
}

String managerMsg(String kind, String who) {
  final has = who.isNotEmpty;
  switch (kind) {
    case 'renew':
      return has ? trf('تم تجديد باقتك من خلال نقطة البيع المعتمدة: {}', [who]) : tr('تم تجديد باقتك من خلال نقطة بيع معتمدة خاصة بالشبكة');
    case 'extend':
      return has ? trf('تم تمديد باقتك من خلال نقطة البيع المعتمدة: {}', [who]) : tr('تم تمديد باقتك من خلال نقطة بيع معتمدة خاصة بالشبكة');
    case 'change':
      return has ? trf('تم تغيير باقتك من خلال نقطة البيع المعتمدة: {}', [who]) : tr('تم تغيير باقتك من خلال نقطة بيع معتمدة خاصة بالشبكة');
  }
  return has ? trf('تم تفعيل باقتك من خلال نقطة البيع المعتمدة: {}', [who]) : tr('تم تفعيل باقتك من خلال نقطة بيع معتمدة خاصة بالشبكة');
}

bool isLoanText(String t) {
  final l = t.toLowerCase();
  return l.contains('سلف') || l.contains('loan') || l.contains('borrow');
}

Widget infoTile(IconData i, String t, String v) => Card(
      child: ListTile(
        leading: IconBadge(i, size: 40),
        title: Text(t, style: const TextStyle(fontSize: 14)),
        trailing: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 190),
          child: Text(v,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      ),
    );

Widget rawCard(dynamic j) => Card(
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        title: const Text('البيانات الخام', style: TextStyle(fontSize: 14)),
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: SelectableText(const JsonEncoder.withIndent('  ').convert(j),
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
        ],
      ),
    );

Widget sectionTitle(BuildContext c, String t) {
  final p = Pal.of(c);
  return Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
    child: Row(children: [
      Container(
          width: 4,
          height: 18,
          decoration: BoxDecoration(gradient: accentGrad(p, vertical: true), borderRadius: BorderRadius.circular(4))),
      const SizedBox(width: 8),
      Text(t, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800)),
    ]),
  );
}

Widget busyIcon(BuildContext c) => SizedBox(
    width: 20,
    height: 20,
    child: CircularProgressIndicator(
        strokeWidth: 2.2, color: Theme.of(c).colorScheme.onPrimary));

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String text;
  const EmptyState(this.icon, this.text, {super.key});
  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Padding(
      padding: const EdgeInsets.all(36),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 52, color: p.sub.withOpacity(0.5)),
        const SizedBox(height: 12),
        Text(text, textAlign: TextAlign.center, style: TextStyle(color: p.sub)),
      ]),
    );
  }
}

class SelectChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const SelectChip({super.key, required this.label, required this.selected, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            gradient: selected ? accentGrad(p) : null,
            color: selected ? null : p.surface,
            border: Border.all(color: selected ? Colors.transparent : p.border),
          ),
          child: Text(label,
              style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                  color: selected ? p.onAccent : p.text)),
        ),
      ),
    );
  }
}

class HeaderBtn extends StatelessWidget {
  final IconData icon;
  final String? label;
  final String tooltip;
  final VoidCallback? onTap;
  const HeaderBtn({super.key, required this.icon, required this.tooltip, this.onTap, this.label});
  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Tooltip(
        message: tr(tooltip),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Opacity(
            opacity: onTap == null ? 0.4 : 1,
            child: Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  shape: BoxShape.circle, color: p.surface, border: Border.all(color: p.border)),
              child: label != null
                  ? mt.Text(label!,
                      style: TextStyle(color: p.text, fontSize: 12.5, fontWeight: FontWeight.w900))
                  : Icon(icon, size: 19, color: p.text),
            ),
          ),
        ),
      ),
    );
  }
}

class BellBtn extends StatelessWidget {
  const BellBtn({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: Inbox.unread,
      builder: (c, n, _) => Stack(clipBehavior: Clip.none, children: [
        HeaderBtn(
          icon: n > 0 ? Icons.notifications_active_rounded : Icons.notifications_none_rounded,
          tooltip: 'صندوق الإشعارات',
          onTap: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => const InboxPage())),
        ),
        if (n > 0)
          Positioned(
            top: 0,
            right: 2,
            child: IgnorePointer(
              child: Container(
                constraints: const BoxConstraints(minWidth: 16),
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(color: coral, borderRadius: BorderRadius.circular(10)),
                child: mt.Text(n > 9 ? '9+' : '$n',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
              ),
            ),
          ),
      ]),
    );
  }
}

class InboxPage extends StatefulWidget {
  const InboxPage({super.key});
  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  List<Map<String, dynamic>> _items = [];
  Set<String> _unread = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await Inbox.all();
    final p = await SharedPreferences.getInstance();
    final read = await Inbox.readIds();
    if (!mounted) return;
    setState(() {
      _items = list;
      _unread = list.map((m) => '${m['id']}').where((id) => !read.contains(id)).toSet();
      _loading = false;
    });
    await Inbox.markAllRead();
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return PageBg(
      child: Scaffold(
        appBar: AppBar(title: const Text('صندوق الإشعارات')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _items.isEmpty
                ? const Center(
                    child: EmptyState(Icons.notifications_none_rounded, 'لا توجد رسائل من الإدارة حتى الآن.'))
                : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [
                    for (var i = 0; i < _items.length; i++)
                      FadeSlide(
                        index: i % 6,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(22),
                            border: Border.all(
                                color: _unread.contains('${_items[i]['id']}') ? p.accent : p.border,
                                width: _unread.contains('${_items[i]['id']}') ? 1.6 : 1),
                          ),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            IconBadge(Icons.campaign_rounded,
                                color: _unread.contains('${_items[i]['id']}') ? gold : null, size: 42),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Row(children: [
                                  Expanded(
                                    child: Text(
                                        '${_items[i]['title'] ?? ''}'.trim().isEmpty
                                            ? 'رسالة من الإدارة'
                                            : '${_items[i]['title']}',
                                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                                  ),
                                  if (_unread.contains('${_items[i]['id']}'))
                                    pill('جديد', bg: gold.withOpacity(0.18), fg: p.accent),
                                ]),
                                if ('${_items[i]['date'] ?? ''}'.trim().isNotEmpty)
                                  Text('${_items[i]['date']}',
                                      textDirection: TextDirection.ltr,
                                      style: TextStyle(color: p.sub, fontSize: 11.5)),
                                if ('${_items[i]['body'] ?? ''}'.trim().isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Text('${_items[i]['body']}',
                                      style: const TextStyle(fontSize: 13.5, height: 1.65)),
                                ],
                                if ('${_items[i]['link'] ?? ''}'.trim().isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  TextButton.icon(
                                    onPressed: () => openLink(context, '${_items[i]['link']}'.trim()),
                                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                                    label: const Text('فتح الرابط'),
                                  ),
                                ],
                              ]),
                            ),
                          ]),
                        ),
                      ),
                  ]),
      ),
    );
  }
}

class NotifSettings extends StatefulWidget {
  final Account acc;
  const NotifSettings({super.key, required this.acc});
  @override
  State<NotifSettings> createState() => _NotifSettingsState();
}

class _NotifSettingsState extends State<NotifSettings> {
  bool _usage = true, _alerts = true, _admin = true;
  String? _diag;
  bool _testing = false;

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _diag = null;
    });
    final r = await Notifier.test();
    if (!mounted) return;
    setState(() {
      _testing = false;
      _diag = r;
    });
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _usage = p.getBool('n_usage') ?? true;
      _alerts = p.getBool('n_alerts') ?? true;
      _admin = p.getBool('n_admin') ?? true;
    });
  }

  Future<void> _set(String key, bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(key, v);
    if (v) await Notifier.requestPermission();
    if (key == 'n_usage') {
      if (v) {
        await AccountNotifier.process(
            dash: widget.acc.dash, service: widget.acc.service, usedMonth: widget.acc.usedMonth);
      } else {
        await Notifier.cancelUsage();
      }
    }
  }

  Widget _tile(IconData i, Color c, String title, String sub, bool v, void Function(bool) f) =>
      SwitchListTile(
        value: v,
        onChanged: f,
        secondary: IconBadge(i, size: 40, color: c),
        title: Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
        subtitle: Text(sub, style: TextStyle(fontSize: 12, color: Pal.of(context).sub)),
      );

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Card(
        child: Column(children: [
          _tile(Icons.data_usage_rounded, cyan, 'عرض استهلاك البيانات في الإشعارات',
              'إشعار دائم يعرض المتبقي والمستهلك وأيام الصلاحية', _usage, (v) {
            setState(() => _usage = v);
            _set('n_usage', v);
          }),
          const Divider(),
          _tile(Icons.notifications_active_rounded, amber, 'تنبيهات التفعيل وانتهاء الاشتراك',
              'تنبيه عند التجديد أو اقتراب الانتهاء أو انتهاء الباقة', _alerts, (v) {
            setState(() => _alerts = v);
            _set('n_alerts', v);
          }),
          const Divider(),
          _tile(Icons.campaign_rounded, violet, 'إشعارات رسائل الإدارة',
              'إشعار على هاتفك عند وصول رسالة جديدة من الإدارة', _admin, (v) {
            setState(() => _admin = v);
            _set('n_admin', v);
          }),
        ]),
      ),
      const SizedBox(height: 6),
      OutlinedButton.icon(
        onPressed: _testing ? null : _test,
        icon: const Icon(Icons.notifications_active_outlined),
        label: const Text('إرسال إشعار تجريبي'),
      ),
      if (_diag != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
          child: Text(_diag!, style: TextStyle(color: p.accent, fontSize: 12.5, height: 1.6)),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
        child: Text('تتحدّث الإشعارات في الخلفية كل 15 دقيقة تقريبًا، وقد تتأخر أكثر مع وضع توفير البطارية.',
            style: TextStyle(color: p.sub, fontSize: 11.5, height: 1.6)),
      ),
    ]);
  }
}

class LangBtn extends StatelessWidget {
  const LangBtn({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: appLang,
      builder: (c, l, _) => HeaderBtn(
        icon: Icons.translate_rounded,
        label: l == 'ar' ? 'EN' : 'ع',
        tooltip: tr('اللغة'),
        onTap: toggleLang,
      ),
    );
  }
}

class FadeSlide extends StatefulWidget {
  final Widget child;
  final int index;
  const FadeSlide({super.key, required this.child, this.index = 0});
  @override
  State<FadeSlide> createState() => _FadeSlideState();
}

class _FadeSlideState extends State<FadeSlide> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 550));

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: 70 * widget.index), () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: CurvedAnimation(parent: _c, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero)
            .animate(CurvedAnimation(parent: _c, curve: Curves.easeOutCubic)),
        child: widget.child,
      ),
    );
  }
}

class Copyright extends StatelessWidget {
  final Color? color;
  const Copyright({super.key, this.color});
  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Text(
        '© ${DateTime.now().year} جميع الحقوق محفوظة\nAlmajarh Computer and Networks',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 11.5, height: 1.7, color: color ?? p.sub),
      ),
    );
  }
}

Future<void> openLink(BuildContext c, String link) async {
  try {
    final ok = await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
    if (!ok && c.mounted) toast(c, 'تعذر فتح الرابط. تأكد من وجود تطبيق مناسب على هاتفك.', ok: false);
  } catch (_) {
    if (c.mounted) toast(c, 'تعذر فتح الرابط. تأكد من وجود تطبيق مناسب على هاتفك.', ok: false);
  }
}

class OfferCard extends StatelessWidget {
  final Map<String, dynamic> o;
  const OfferCard(this.o, {super.key});

  @override
  Widget build(BuildContext context) {
    final title = '${o['title'] ?? ''}'.trim();
    final body = '${o['body'] ?? ''}'.trim();
    final badge = '${o['badge'] ?? ''}'.trim();
    final link = '${o['link'] ?? ''}'.trim();
    final btn = '${o['button'] ?? ''}'.trim();
    final until = '${o['until'] ?? ''}'.trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: const LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0xFF1B4DA8), Color(0xFF0B2A5E)]),
        border: Border.all(color: gold.withOpacity(0.55), width: 1.2),
        boxShadow: [BoxShadow(color: navy700.withOpacity(0.35), blurRadius: 20, offset: const Offset(0, 8))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const IconBadge(Icons.local_offer_rounded, color: gold, size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Text(title.isEmpty ? 'عرض خاص' : title,
                style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900)),
          ),
          if (badge.isNotEmpty) pill(badge, bg: gold, fg: navy900),
        ]),
        if (body.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(body,
              style: TextStyle(color: Colors.white.withOpacity(0.85), fontSize: 13.5, height: 1.6)),
        ],
        if (until.isNotEmpty || link.isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(children: [
            if (until.isNotEmpty)
              Expanded(
                child: Text('ينتهي العرض: $until',
                    style: TextStyle(color: Colors.white.withOpacity(0.6), fontSize: 12)),
              )
            else
              const Spacer(),
            if (link.isNotEmpty)
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: gold,
                    foregroundColor: navy900,
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10)),
                onPressed: () => openLink(context, link),
                child: Text(btn.isEmpty ? 'تفاصيل' : btn),
              ),
          ]),
        ],
      ]),
    );
  }
}

class RingPainter extends CustomPainter {
  final double progress;
  final Color color, track;
  final double stroke;
  RingPainter(this.progress, this.color, this.track, this.stroke);

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    canvas.drawArc(
        r,
        0,
        2 * pi,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = track);
    if (progress <= 0) return;
    final pr = progress.clamp(0.02, 1.0).toDouble();
    final sweep = 2 * pi * pr;
    canvas.drawArc(
        r,
        -pi / 2,
        sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = color.withOpacity(0.45)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7));
    canvas.drawArc(
        r,
        -pi / 2,
        sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..shader = SweepGradient(
            startAngle: 0,
            endAngle: sweep,
            colors: [color.withOpacity(0.5), color],
            transform: const GradientRotation(-pi / 2),
          ).createShader(Offset.zero & size));
    final ang = -pi / 2 + sweep;
    final ctr = r.center;
    final rad = r.width / 2;
    canvas.drawCircle(Offset(ctr.dx + rad * cos(ang), ctr.dy + rad * sin(ang)), stroke * 0.3,
        Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(RingPainter o) =>
      o.progress != progress || o.color != color || o.track != track;
}

class RingGauge extends StatelessWidget {
  final Color color;
  final double? progress;
  final String value, unit, label;
  final String? sub;
  final String? hint;
  final double size;
  const RingGauge(
      {super.key,
      required this.color,
      required this.progress,
      required this.value,
      required this.unit,
      required this.label,
      this.sub,
      this.hint,
      this.size = 110});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: size,
        height: size,
        child: Stack(alignment: Alignment.center, children: [
          TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: (progress ?? 0).clamp(0.0, 1.0).toDouble()),
            duration: const Duration(milliseconds: 1300),
            curve: Curves.easeOutCubic,
            builder: (c, v, _) => CustomPaint(
              size: Size(size, size),
              painter: RingPainter(v, color,
                  p.dark ? Colors.white.withOpacity(0.09) : const Color(0xFFE3E9F4), size * 0.085),
            ),
          ),
          SizedBox(
            width: size * 0.62,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(value,
                    style: TextStyle(
                        fontSize: size * 0.24, fontWeight: FontWeight.w900, color: p.text, height: 1.1)),
                if (unit.isNotEmpty)
                  Text(unit,
                      style: TextStyle(
                          fontSize: size * 0.12, fontWeight: FontWeight.w700, color: p.sub)),
                if (hint != null && hint!.isNotEmpty)
                  Text(hint!,
                      style: TextStyle(fontSize: size * 0.09, fontWeight: FontWeight.w600, color: p.sub)),
              ]),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 8),
      Text(label,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: p.text)),
      if (sub != null) Text(sub!, style: TextStyle(fontSize: 10.5, color: p.sub)),
    ]);
  }
}

class WalletStrip extends StatelessWidget {
  final dynamic balance;
  final VoidCallback onCharge;
  const WalletStrip({super.key, required this.balance, required this.onCharge});

  @override
  Widget build(BuildContext context) {
    final neg = (toNum(balance) ?? 0) < 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFFFBE08A), Color(0xFFE9A92E), Color(0xFFC98A1E)],
        ),
        boxShadow: [BoxShadow(color: gold.withOpacity(0.28), blurRadius: 20, offset: const Offset(0, 8))],
      ),
      child: ValueListenableBuilder<bool>(
        valueListenable: hideBal,
        builder: (c, hidden, _) => Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: navy800,
              border: Border.all(color: Colors.white.withOpacity(0.5), width: 1.5),
            ),
            child: const Icon(Icons.account_balance_wallet_rounded, color: gold, size: 22),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Text('رصيد المحفظة',
                    style: TextStyle(color: navy900.withOpacity(0.72), fontSize: 12, fontWeight: FontWeight.w700)),
                if (neg && !hidden) ...[
                  const SizedBox(width: 6),
                  pill('مديونية', bg: navy900.withOpacity(0.85), fg: coral),
                ],
              ]),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: hidden
                    ? const Text('••••••',
                        style: TextStyle(color: navy900, fontSize: 24, fontWeight: FontWeight.w900, letterSpacing: 2))
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(moneyNum(balance),
                              style: const TextStyle(color: navy900, fontSize: 26, fontWeight: FontWeight.w900)),
                          if (Cur.symbol.isNotEmpty) ...[
                            const SizedBox(width: 5),
                            Text(Cur.symbol,
                                style: TextStyle(color: navy900.withOpacity(0.8), fontSize: 13, fontWeight: FontWeight.w800)),
                          ],
                        ],
                      ),
              ),
            ]),
          ),
          IconButton(
            tooltip: hidden ? tr('إظهار الرصيد') : tr('إخفاء الرصيد'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
            onPressed: toggleHideBal,
            icon: Icon(hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                color: navy900.withOpacity(0.8), size: 22),
          ),
          Material(
            color: navy800,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onCharge,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.add_card_rounded, color: gold, size: 18),
                  SizedBox(width: 5),
                  Text('شحن', style: TextStyle(color: gold, fontSize: 13, fontWeight: FontWeight.w800)),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// يعرض رقم الكرت (اسم المستخدم) كرمز QR ليقرأه صاحب نقطة البيع بالكاميرا
/// بدل كتابة الرقم الطويل (12 أو 14 رقمًا) يدويًا.
Future<void> showCardQr(BuildContext c, String number) async {
  final n = number.trim();
  if (n.isEmpty || n == '—') {
    toast(c, 'رقم الكرت غير متوفر حاليًا', ok: false);
    return;
  }
  final p = Pal.of(c);
  await showModalBottomSheet<void>(
    context: c,
    isScrollControlled: true,
    backgroundColor: p.solid,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (b) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 44,
            height: 4,
            decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(4)),
          ),
          const SizedBox(height: 14),
          const Text('رمز QR للكرت', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
          const SizedBox(height: 6),
          Text('أعطِ هذا الرمز لصاحب نقطة البيع ليصوّره بالكاميرا',
              textAlign: TextAlign.center, style: TextStyle(color: p.sub, fontSize: 13)),
          const SizedBox(height: 16),
          // خلفية بيضاء ومنطقة هادئة حول الباركود ضرورية لنجاح القراءة في الوضع الداكن أيضًا
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: gold.withOpacity(0.5), width: 1.2),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              BarcodeWidget(
                barcode: Barcode.qrCode(errorCorrectLevel: BarcodeQRCorrectionLevel.medium),
                data: n,
                drawText: false,
                width: 220,
                height: 220,
                color: Colors.black,
                backgroundColor: Colors.white,
                errorBuilder: (ctx, err) => const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('تعذر إنشاء الرمز', style: TextStyle(color: Colors.black54)),
                ),
              ),
              const SizedBox(height: 10),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: mt.Text(n,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                        color: Colors.black,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 3)),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: n));
                  if (b.mounted) toast(b, 'تم نسخ رقم الكرت');
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('نسخ الرقم'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: () => Navigator.pop(b),
                child: const Text('تم'),
              ),
            ),
          ]),
        ]),
      ),
    ),
  );
}

Future<void> showChargeSheet(BuildContext c, Account acc, Future<void> Function(Widget) open) async {
  if (kPayMethods.isEmpty || !RCfg.flag('pay')) {
    await open(const RedeemPage());
    return;
  }
  final p = Pal.of(c);
  final choice = await showModalBottomSheet<int>(
    context: c,
    backgroundColor: p.solid,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (b) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 44,
            height: 4,
            decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(4)),
          ),
          const SizedBox(height: 14),
          const Text('اختر طريقة الشحن', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
          const SizedBox(height: 10),
          Card(
            child: ListTile(
              leading: const IconBadge(Icons.credit_card_rounded, color: gold, size: 44),
              title: const Text('شحن بكرت', style: TextStyle(fontWeight: FontWeight.w800)),
              subtitle: const Text('أدخل رقم الكرت'),
              trailing: const Icon(Icons.chevron_left_rounded),
              onTap: () => Navigator.pop(b, 1),
            ),
          ),
          Card(
            child: ListTile(
              leading: const IconBadge(Icons.payments_rounded, color: Color(0xFFFB923C), size: 44),
              title: const Text('دفع / تحويل', style: TextStyle(fontWeight: FontWeight.w800)),
              subtitle: const Text('حوّل المبلغ وأرسل الإيصال'),
              trailing: const Icon(Icons.chevron_left_rounded),
              onTap: () => Navigator.pop(b, 2),
            ),
          ),
        ]),
      ),
    ),
  );
  if (choice == 1) {
    await open(const RedeemPage());
  } else if (choice == 2) {
    await open(PayPage(acc: acc));
  }
}

class FloatingNav extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  const FloatingNav({super.key, required this.index, required this.onTap});

  static const _items = [
    [Icons.home_outlined, Icons.home_rounded, 'الرئيسية'],
    [Icons.layers_outlined, Icons.layers_rounded, 'الباقات'],
    [Icons.bar_chart_outlined, Icons.bar_chart_rounded, 'الاستهلاك'],
    [Icons.receipt_long_outlined, Icons.receipt_long_rounded, 'السجلات'],
    [Icons.person_outline, Icons.person_rounded, 'حسابي'],
  ];

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 12),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        decoration: BoxDecoration(
          color: p.dark ? const Color(0xFF0F1F47).withOpacity(0.96) : Colors.white,
          borderRadius: BorderRadius.circular(30),
          border: Border.all(color: p.border),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withOpacity(p.dark ? 0.4 : 0.10),
                blurRadius: 24,
                offset: const Offset(0, 8))
          ],
        ),
        child: Row(children: [
          for (var i = 0; i < _items.length; i++)
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: () => onTap(i),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    padding: EdgeInsets.symmetric(horizontal: i == index ? 20 : 12, vertical: 6),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      gradient: i == index ? accentGrad(p) : null,
                    ),
                    child: Icon((i == index ? _items[i][1] : _items[i][0]) as IconData,
                        size: 23, color: i == index ? p.onAccent : p.sub),
                  ),
                  const SizedBox(height: 3),
                  Text(_items[i][2] as String,
                      style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: i == index ? FontWeight.w800 : FontWeight.w600,
                          color: i == index ? p.accent : p.sub)),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}

// ───────────────────────── Loan store ─────────────────────────

class LoanStore {
  static String get _key => 'loan_${api.username}';

  static Future<Map<String, dynamic>?> read() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw == null) return null;
      final j = jsonDecode(raw);
      return j is Map ? Map<String, dynamic>.from(j) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(Map<String, dynamic> m) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_key, jsonEncode(m));
    } catch (_) {}
  }

  static Future<void> clear() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_key);
    } catch (_) {}
  }
}

// ───────────────────────── App ─────────────────────────

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeMode,
      builder: (c, mode, _) => MaterialApp(
        title: 'Fawtara',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: mode,
        builder: (c, child) => ValueListenableBuilder<String>(
          valueListenable: appLang,
          builder: (c2, l, _) => Directionality(
            textDirection: l == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            child: child!,
          ),
        ),
        home: const SplashPage(),
      ),
    );
  }
}

Widget logoImg(double size) =>
    Image.asset('assets/logo.png', width: size, height: size, fit: BoxFit.contain);

const brandGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(0xFF050C20), Color(0xFF0B2A5E)],
);

// ───────────────────────── Splash ─────────────────────────

class SplashPage extends StatefulWidget {
  const SplashPage({super.key});
  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..forward();

  @override
  void initState() {
    super.initState();
    _go();
  }

  Future<void> _cfg() async {
    try {
      await ServerConfig.init();
    } catch (_) {}
  }

  Future<void> _go() async {
    await Future.wait([_cfg(), Future.delayed(const Duration(milliseconds: 2000))]);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 550),
      pageBuilder: (_, __, ___) => const LoginPage(),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    ));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curve = CurvedAnimation(parent: _c, curve: Curves.easeOutBack);
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(gradient: brandGradient),
        child: Stack(children: [
          Positioned(
            top: -100,
            right: -80,
            child: Container(
              width: 320,
              height: 320,
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(colors: [gold.withOpacity(0.22), gold.withOpacity(0)])),
            ),
          ),
          Positioned.fill(
           child: SafeArea(
            child: Column(children: [
              const Spacer(flex: 3),
              FadeTransition(
                opacity: _c,
                child: ScaleTransition(scale: curve, child: logoImg(230)),
              ),
              const SizedBox(height: 22),
              FadeTransition(
                opacity: _c,
                child: Text(RCfg.t('tagline', 'اشتراكك بين يديك'),
                    style: TextStyle(
                        color: Colors.white.withOpacity(0.8), fontSize: 17, letterSpacing: 0.5)),
              ),
              const Spacer(flex: 3),
              const SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: gold)),
              const SizedBox(height: 18),
              Copyright(color: Colors.white.withOpacity(0.55)),
            ]),
           ),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── Login ─────────────────────────

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _srv = TextEditingController();
  final _usr = TextEditingController();
  final _pwd = TextEditingController();
  bool _busy = true, _remember = true, _hide = true;
  String? _err;
  int _taps = 0;
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  // حقل عنوان السيرفر لا يظهر للعميل أبدًا: العنوان مضبوط داخل التطبيق (lib/settings.dart).
  bool get _showSrv => false;

  void _onLang() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    appLang.addListener(_onLang);
    _init();
  }

  @override
  void dispose() {
    appLang.removeListener(_onLang);
    super.dispose();
  }

  Future<void> _retryCfg() async {
    setState(() => _busy = true);
    try {
      await ServerConfig.init();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _busy = false);
    if (!RCfg.maintenanceOn) _init();
  }

  Widget _maintenance(BuildContext context) {
    final p = Pal.of(context);
    return PageBg(
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                logoImg(140),
                const SizedBox(height: 22),
                const IconBadge(Icons.construction_rounded, size: 66),
                const SizedBox(height: 16),
                const Text('صيانة', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
                const SizedBox(height: 8),
                Text(RCfg.maintenanceMsg,
                    textAlign: TextAlign.center, style: TextStyle(color: p.sub, height: 1.7)),
                const SizedBox(height: 22),
                FilledButton.icon(
                  onPressed: _busy ? null : _retryCfg,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('إعادة المحاولة'),
                ),
                const Copyright(),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _init() async {
    final p = await SharedPreferences.getInstance();
    if (RCfg.maintenanceOn) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    _srv.text = p.getString('srv') ?? '';
    _usr.text = p.getString('usr') ?? p.getString('last_usr') ?? '';
    final pw = p.getString('pwd');
    if (pw != null) _pwd.text = pw;
    final haveSrv = ServerConfig.server.isNotEmpty;
    if (haveSrv && _usr.text.isNotEmpty && (pw ?? '').isNotEmpty) {
      await _login();
    } else if (mounted) {
      setState(() => _busy = false);
    }
  }

  void _logoTap() {
    final now = DateTime.now();
    if (now.difference(_last) > const Duration(seconds: 2)) _taps = 0;
    _last = now;
    _taps++;
    if (_taps >= 7) {
      _taps = 0;
      _adminDialog();
    }
  }

  Future<void> _adminDialog() async {
    if (kAdminPin.isEmpty) return;
    final pc = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        icon: const IconBadge(Icons.admin_panel_settings_rounded, size: 56),
        title: const Text('وضع المدير', textAlign: TextAlign.center),
        content: TextField(
          controller: pc,
          obscureText: true,
          autofocus: true,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: tr('الرمز السري')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(d, pc.text == kAdminPin),
              child: const Text('دخول')),
        ],
      ),
    );
    if (ok != true) {
      if (ok == false && mounted) toast(context, 'الرمز السري غير صحيح.', ok: false);
      return;
    }
    if (!mounted) return;
    final sc = TextEditingController(text: ServerConfig.server);
    final cc = TextEditingController(text: Cur.override);
    final act = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        icon: const IconBadge(Icons.dns_rounded, size: 56),
        title: const Text('عنوان السيرفر', textAlign: TextAlign.center),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: sc,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(labelText: tr('العنوان'), hintText: 'http://10.0.0.1'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: cc,
            decoration: InputDecoration(
                labelText: tr('العملة (اتركها فارغة للاكتشاف التلقائي)'),
                hintText: Cur.symbol.isEmpty ? tr('مثال: ل.س') : Cur.symbol),
          ),
          const SizedBox(height: 10),
          const Text('يُحفظ على هذا الجهاز فقط. "إعادة الضبط" ترجع للإعدادات الأصلية.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, 'reset'), child: const Text('إعادة الضبط')),
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(d, 'save'), child: const Text('حفظ')),
        ],
      ),
    );
    if (act == 'save') {
      await Cur.setOverride(cc.text);
      await ServerConfig.setOverride(sc.text);
    } else if (act == 'reset') {
      await Cur.setOverride('');
      await ServerConfig.setOverride('');
    } else {
      return;
    }
    if (mounted) {
      setState(() {});
      toast(context, 'تم الحفظ');
    }
  }

  Future<void> _login() async {
    final showSrv = _showSrv;
    if (ServerConfig.server.isEmpty) {
      setState(() {
        _busy = false;
        _err = 'عنوان الخادم غير مضبوط داخل التطبيق. تواصل مع مزوّد الخدمة.';
      });
      return;
    }
    if ((showSrv && _srv.text.trim().isEmpty) || _usr.text.trim().isEmpty || _pwd.text.isEmpty) {
      setState(() {
        _busy = false;
        _err = 'يرجى تعبئة جميع الحقول المطلوبة.';
      });
      return;
    }
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      api.base = showSrv ? Api.normalize(_srv.text) : ServerConfig.server;
      await api.login(_usr.text.trim(), _pwd.text);
      final p = await SharedPreferences.getInstance();
      if (showSrv) await ServerConfig.setManual(_srv.text);
      await p.setString('usr', _usr.text.trim());
      await p.setString('last_usr', _usr.text.trim());
      if (_remember) {
        await p.setString('pwd', _pwd.text);
      } else {
        await p.remove('pwd');
      }
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const HomeShell()));
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _err = e.msg;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _err = 'حدث خطأ غير متوقع. أغلق التطبيق وافتحه من جديد، وإن استمر الخطأ تواصل مع مزوّد الخدمة.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (RCfg.maintenanceOn) return _maintenance(context);
    final p = Pal.of(context);
    return PageBg(
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(children: [
                  Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    const LangBtn(),
                    HeaderBtn(
                      icon: p.dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                      tooltip: p.dark ? 'الوضع النهاري' : 'الوضع الليلي',
                      onTap: () => toggleTheme(context),
                    ),
                  ]),
                  FadeSlide(
                    index: 0,
                    child: GestureDetector(onTap: _logoTap, child: logoImg(170)),
                  ),
                  FadeSlide(
                    index: 1,
                    child: Text(RCfg.t('login_sub', 'مرحبًا بك، سجّل دخولك لإدارة اشتراكك'),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.sub, fontSize: 14.5)),
                  ),
                  const SizedBox(height: 18),
                  FadeSlide(
                    index: 2,
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_showSrv) ...[
                              TextField(
                                controller: _srv,
                                enabled: !_busy,
                                keyboardType: TextInputType.url,
                                textDirection: TextDirection.ltr,
                                decoration: InputDecoration(
                                  labelText: tr('عنوان السيرفر'),
                                  hintText: 'example.com',
                                  prefixIcon: Icon(Icons.dns_outlined),
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            TextField(
                              controller: _usr,
                              enabled: !_busy,
                              textDirection: TextDirection.ltr,
                              autocorrect: false,
                              decoration: InputDecoration(
                                labelText: tr('اسم المستخدم'),
                                prefixIcon: Icon(Icons.person_outline_rounded),
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _pwd,
                              enabled: !_busy,
                              obscureText: _hide,
                              textDirection: TextDirection.ltr,
                              onSubmitted: (_) => _login(),
                              decoration: InputDecoration(
                                labelText: tr('كلمة المرور'),
                                prefixIcon: const Icon(Icons.lock_outline_rounded),
                                suffixIcon: IconButton(
                                  icon: Icon(_hide
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined),
                                  onPressed: () => setState(() => _hide = !_hide),
                                ),
                              ),
                            ),
                            CheckboxListTile(
                              value: _remember,
                              onChanged: _busy ? null : (v) => setState(() => _remember = v ?? true),
                              title: const Text('تسجيل دخول تلقائي', style: TextStyle(fontSize: 14)),
                              contentPadding: EdgeInsets.zero,
                              controlAffinity: ListTileControlAffinity.leading,
                            ),
                            if (_err != null) banner(context, false, _err!),
                            const SizedBox(height: 10),
                            FilledButton(
                              onPressed: _busy ? null : _login,
                              child: _busy ? busyIcon(context) : const Text('تسجيل الدخول'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const Copyright(),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── Account model & alerts ─────────────────────────

class Account {
  Map<String, dynamic> dash = {}, service = {}, user = {};
  List<String> perms = [];
  num? usedMonth;
  List<Map<String, dynamic>> invoices = [];
  Map<String, dynamic>? loan;
  bool? online;
  Map<String, dynamic>? lastSession;

  bool has(String p) => perms.contains(p);
  num? get balance => toNum(dash['balance'] ?? user['balance']);
  List<Map<String, dynamic>> get unpaid =>
      invoices.where((i) => toNum(i['paid']) != 1 && !isManagerInvoice(i)).toList();
  bool get hasLoan => loan != null;
  String get loanName {
    final n = loan?['name'];
    return n is String ? n : '';
  }

  num? get loanMb => toNum(loan?['mb']);
}

List<AlertData> buildAlerts(Account a, String? error) {
  final out = <AlertData>[];
  final an = RCfg.announcement;
  final anT = '${an['title'] ?? ''}'.trim();
  final anM = '${an['msg'] ?? ''}'.trim();
  if (anT.isNotEmpty || anM.isNotEmpty) {
    final lv = '${an['level'] ?? 'info'}';
    final level = ['ok', 'info', 'warn', 'danger'].contains(lv) ? lv : 'info';
    out.add(AlertData(
        level,
        level == 'ok'
            ? Icons.check_circle_rounded
            : (level == 'danger' ? Icons.error_rounded : Icons.campaign_rounded),
        anT.isEmpty ? 'إعلان' : anT,
        anM));
  }
  if (error != null) {
    out.add(AlertData('danger', Icons.wifi_off_rounded, 'تعذر تحديث البيانات', error));
  }
  if (a.hasLoan) {
    final name = a.loanName;
    final mb = a.loanMb;
    out.add(AlertData(
        'warn',
        Icons.request_quote_rounded,
        'تم سحب سلفة',
        '${trf('لديك سلفة{}{}.', [name.isNotEmpty ? ' ($name)' : '', (mb != null && mb > 0) ? trf(' بحجم {}', [fmtMega(mb)]) : ''])} '
            '${tr('سيُخصم هذا الحجم من الباقة التي تجددها لاحقًا، وسيختفي هذا التنبيه تلقائيًا بعد تجديد اشتراكك.')}'));
  }
  final others = a.unpaid.length;
  if (others > 0) {
    final sum = a.unpaid.fold<num>(0, (x, i) => x + (toNum(i['amount']) ?? 0));
    out.add(AlertData('warn', Icons.receipt_long_rounded, 'فواتير غير مسددة',
        trf('لديك {} {} غير مدفوعة{}.', [
          '$others',
          tr(others == 1 ? 'فاتورة' : 'فواتير'),
          sum > 0 ? trf(' بقيمة {}', [money(sum)]) : ''
        ])));
  }
  final bal = a.balance;
  if (bal != null && bal < 0) {
    out.add(AlertData('danger', Icons.account_balance_wallet_rounded, 'رصيد سالب',
        hideBal.value
            ? 'رصيد حسابك سالب، يرجى شحن الرصيد لتجنب انقطاع الخدمة.'
            : 'رصيد حسابك ${money(bal)}، يرجى شحن الرصيد لتجنب انقطاع الخدمة.'));
  }
  final st = asMap(a.service['subscription_status']);
  if (st['expiration'] == false) {
    out.add(const AlertData('danger', Icons.event_busy_rounded, 'انتهى اشتراكك',
        'باقة الإنترنت منتهية الصلاحية، جدّد اشتراكك لاستعادة الخدمة.'));
  }
  if (st['traffic'] == false) {
    out.add(const AlertData('danger', Icons.data_usage_rounded, 'استُهلكت الباقة بالكامل',
        'انتهى حجم الباقة، جدّد أو مدّد اشتراكك لمتابعة التصفح.'));
  }
  if (st['uptime'] == false) {
    out.add(const AlertData('danger', Icons.timer_off_rounded, 'انتهى وقت الاتصال',
        'وقت الاتصال المسموح به في باقتك انتهى.'));
  }
  final days = toNum(a.dash['remaining_days']);
  if (days != null && days >= 0 && days <= 3 && st['expiration'] != false) {
    out.add(AlertData('info', Icons.hourglass_bottom_rounded, 'اقترب موعد الانتهاء',
        days == 0
            ? tr('ينتهي اشتراكك اليوم، جدّد باقتك لتجنب الانقطاع.')
            : trf('ينتهي اشتراكك خلال {}، جدّد باقتك لتجنب الانقطاع.', [
                days.toInt() == 1
                    ? tr('يوم واحد')
                    : (days.toInt() == 2 ? tr('يومين') : trf('{} أيام', ['${days.toInt()}']))
              ])));
  }
  return out;
}

// ───────────────────────── Shell ─────────────────────────

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  Account? _acc;
  String? _err;
  bool _loading = true;
  bool _minElapsed = false;

  bool get _welcome => !_minElapsed || (_loading && _acc == null);

  void _onLang() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    appLang.removeListener(_onLang);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    appLang.addListener(_onLang);
    Future.microtask(Notifier.requestPermission);
    Future.delayed(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _minElapsed = true);
    });
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final r = await Future.wait([
        api.get('dashboard'),
        api.get('service'),
        api.get('user'),
      ]);
      final a = Account();
      a.dash = asMap(r[0]['data']);
      a.service = asMap(r[1]['data']);
      a.user = asMap(r[2]['data']);
      gUser = a.user;
      Cur.scan(r[0]);
      Cur.scan(r[1]);
      Cur.scan(r[2]);
      final pm = r[2]['permissions'];
      a.perms = pm is List ? pm.map((e) => '$e').toList() : <String>[];
      try {
        final now = DateTime.now();
        final j = await api.post('traffic', {
          'report_type': 'daily',
          'month': now.month,
          'year': now.year,
          'user_id': null,
        });
        final tot = asMap(j['data'])['total'];
        if (tot is List) a.usedMonth = tot.fold<num>(0, (x, e) => x + (toNum(e) ?? 0));
      } catch (_) {}
      try {
        final j = await api.post('index/invoice', {
          'page': 1,
          'count': 20,
          'sortBy': 'id',
          'direction': 'desc',
        });
        a.invoices = asList(j['data']);
        Cur.scan(j);
        for (final i in a.invoices.take(3)) {
          Cur.scan(i);
        }
      } catch (_) {}
      try {
        final j = await api.post('index/session', {
          'page': 1,
          'count': 1,
          'sortBy': 'radacctid',
          'direction': 'desc',
        });
        final l = asList(j['data']);
        if (l.isEmpty) {
          a.online = false;
        } else {
          a.lastSession = l.first;
          a.online = l.first['acctstoptime'] == null;
        }
      } catch (_) {
        a.online = null;
      }
      var loan = await LoanStore.read();
      if (loan != null) {
        // السلفة تُسدَّد من حجم الباقة عند التجديد؛ نكتشف التجديد بتقدّم تاريخ الانتهاء.
        final cur = parseDt(a.service['expiration']);
        final base = parseDt(loan['exp']);
        final at = toNum(loan['at']);
        final old = at != null &&
            DateTime.now().millisecondsSinceEpoch - at > 90 * 24 * 3600 * 1000;
        if (base == null) {
          if (cur != null) {
            loan['exp'] = a.service['expiration'];
            await LoanStore.save(loan);
          }
        } else if (old || (cur != null && cur.isAfter(base.add(const Duration(hours: 24))))) {
          await LoanStore.clear();
          loan = null;
        }
      }
      a.loan = loan;
      if (!mounted) return;
      setState(() {
        _acc = a;
        _loading = false;
      });
      try {
        await AccountNotifier.process(
            dash: a.dash, service: a.service, usedMonth: a.usedMonth, invoices: a.invoices);
        final fresh = await Inbox.sync(api.username);
        if (fresh.isNotEmpty && mounted) toast(context, 'وصلتك رسالة جديدة من الإدارة');
      } catch (_) {}
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _err = e.msg;
          _loading = false;
        });
      }
    }
  }

  Future<void> _logout() async {
    if (!await confirm(context, 'تسجيل الخروج', 'هل تريد تسجيل الخروج من حسابك؟',
        icon: Icons.logout_rounded, yes: 'خروج')) {
      return;
    }
    final p = await SharedPreferences.getInstance();
    await p.remove('pwd');
    await p.remove('usr'); // لا إشعارات ولا رسائل لحساب خرج منه العميل
    api.token = null;
    api.password = '';
    api.username = '';
    gUser = {};
    Inbox.unread.value = 0;
    await Notifier.cancelAll();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginPage()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    const titles = ['Fawtara', 'الباقات', 'الاستهلاك', 'السجلات', 'حسابي'];
    final p = Pal.of(context);
    Widget body;
    if (_loading && _acc == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_acc == null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const IconBadge(Icons.cloud_off_rounded, size: 76),
            const SizedBox(height: 18),
            Text(_err ?? 'تعذر تحميل بياناتك. تحقق من الإنترنت ثم اضغط "حاول مجددًا".', textAlign: TextAlign.center),
            const SizedBox(height: 18),
            FilledButton(onPressed: _load, child: const Text('حاول مجددًا')),
            TextButton(onPressed: _logout, child: const Text('تسجيل الخروج')),
          ]),
        ),
      );
    } else {
      final a = _acc!;
      switch (_tab) {
        case 0:
          body = HomeTab(
              acc: a,
              onRefresh: _load,
              error: _err,
              onGoPackages: () => setState(() => _tab = 1));
          break;
        case 1:
          body = PackagesTab(acc: a, onDone: _load);
          break;
        case 2:
          body = const UsageTab();
          break;
        case 3:
          body = const RecordsTab();
          break;
        default:
          body = AccountTab(acc: a, onLogout: _logout, onChanged: _load);
      }
    }
    final scaffold = Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 66,
        titleSpacing: 16,
        title: _tab == 0
            ? FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  logoImg(36),
                  const SizedBox(width: 8),
                  Text('Fawtara',
                      style: TextStyle(
                          color: p.accent,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                          fontSize: 20)),
                ]),
              )
            : Text(titles[_tab]),
        actions: [
          const LangBtn(),
          HeaderBtn(
            icon: p.dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
            tooltip: p.dark ? 'الوضع النهاري' : 'الوضع الليلي',
            onTap: () => toggleTheme(context),
          ),
          const BellBtn(),
          HeaderBtn(icon: Icons.logout_rounded, tooltip: tr('تسجيل الخروج'), onTap: _logout),
          const SizedBox(width: 8),
        ],
      ),
      body: body,
      bottomNavigationBar: FloatingNav(index: _tab, onTap: (i) => setState(() => _tab = i)),
    );
    final u = _acc?.user ?? const <String, dynamic>{};
    return Stack(children: [
      PageBg(child: scaffold),
      Positioned.fill(
        child: IgnorePointer(
          ignoring: !_welcome,
          child: AnimatedOpacity(
            opacity: _welcome ? 1 : 0,
            duration: const Duration(milliseconds: 600),
            child: WelcomeOverlay(name: u['name'] ?? u['username']),
          ),
        ),
      ),
    ]);
  }
}

class WelcomeOverlay extends StatelessWidget {
  final dynamic name;
  const WelcomeOverlay({super.key, this.name});
  @override
  Widget build(BuildContext context) {
    final n = (name == null || '$name'.trim().isEmpty) ? '' : '$name'.trim();
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: const BoxDecoration(gradient: brandGradient),
        child: Stack(children: [
          Positioned(
            bottom: -120,
            left: -100,
            child: Container(
              width: 340,
              height: 340,
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(colors: [cyan.withOpacity(0.18), cyan.withOpacity(0)])),
            ),
          ),
          Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              logoImg(150),
              const SizedBox(height: 24),
              Text('أهلًا بك',
                  style: TextStyle(color: Colors.white.withOpacity(0.78), fontSize: 20)),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(n.isEmpty ? '...' : n,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
              ),
              const SizedBox(height: 12),
              Text(RCfg.t('welcome_sub', 'يسعدنا خدمتك في Fawtara'),
                  style: TextStyle(
                      color: gold.withOpacity(0.95), fontSize: 15, fontWeight: FontWeight.w700)),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ───────────────────────── Home ─────────────────────────

class ServiceTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  const ServiceTile(
      {super.key, required this.icon, required this.label, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: p.border),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            IconBadge(icon, color: color, size: 50),
            const SizedBox(height: 8),
            Text(label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, height: 1.3)),
          ]),
        ),
      ),
    );
  }
}

class ActionOrb extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  const ActionOrb(
      {super.key, required this.icon, required this.label, required this.color, required this.onTap});
  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(children: [
            IconBadge(icon, color: color, size: 58),
            const SizedBox(height: 8),
            Text(label,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
    );
  }
}

class HomeTab extends StatelessWidget {
  final Account acc;
  final Future<void> Function() onRefresh;
  final VoidCallback onGoPackages;
  final String? error;
  const HomeTab(
      {super.key,
      required this.acc,
      required this.onRefresh,
      required this.onGoPackages,
      this.error});

  Future<void> _open(BuildContext c, Widget page) async {
    await Navigator.of(c).push(MaterialPageRoute(builder: (_) => page));
    await onRefresh();
  }

  Widget _val(String v) =>
      Text(v, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15));

  Widget _infoRow(BuildContext c, IconData i, String t, Widget v, {Color? color}) => ListTile(
        leading: IconBadge(i, size: 40, color: color),
        title: Text(t, style: TextStyle(fontSize: 12.5, color: Pal.of(c).sub)),
        subtitle: Padding(padding: const EdgeInsets.only(top: 2), child: v),
      );

  Widget _kv(BuildContext c, IconData i, String label, String value,
      {bool copy = false, bool ltr = false}) {
    final p = Pal.of(c);
    final can = value != '—';
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 4, 8),
      decoration: BoxDecoration(
        color: p.dark ? Colors.white.withOpacity(0.04) : const Color(0xFFF4F7FC),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Row(children: [
        Icon(i, size: 18, color: p.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: p.sub, fontSize: 11)),
            const SizedBox(height: 1),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(value,
                  textDirection: ltr ? TextDirection.ltr : null,
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800)),
            ),
          ]),
        ),
        if (copy && can)
          IconButton(
            tooltip: tr('نسخ'),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            icon: Icon(Icons.copy_rounded, size: 17, color: p.accent),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: value));
              if (c.mounted) toast(c, trf('تم نسخ {}', [label]));
            },
          )
        else
          const SizedBox(width: 8),
      ]),
    );
  }

  Widget _connectionCard(BuildContext c) {
    final p = Pal.of(c);
    final on = acc.online;
    final ls = acc.lastSession;
    final live = on == true;
    String f(String k) => s(ls?[k]);
    String dur() {
      if (ls == null) return '—';
      final d = durationBetween(ls['acctstarttime'], ls['acctstoptime'] ?? ls['acctupdatetime']);
      return d.isEmpty ? '—' : d;
    }

    final down = toNum(ls?['acctoutputoctets']);
    final up = toNum(ls?['acctinputoctets']);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            IconBadge(Icons.wifi_tethering_rounded, color: live ? mint : null, size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('حالة الاتصال', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
                Text(live ? 'الجلسة الحالية' : 'آخر جلسة',
                    style: TextStyle(color: p.sub, fontSize: 12)),
              ]),
            ),
            pill(live ? '● متصل الآن' : '○ غير متصل',
                bg: live ? mint.withOpacity(0.15) : p.border,
                fg: live ? mint : p.sub),
          ]),
          if (ls == null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('لا توجد جلسات مسجلة بعد.', style: TextStyle(color: p.sub)),
            )
          else ...[
            const SizedBox(height: 12),
            _kv(c, Icons.language_rounded, 'عنوان IP', f('framedipaddress'), copy: true, ltr: true),
            const SizedBox(height: 8),
            _kv(c, Icons.memory_rounded, 'عنوان MAC', f('callingstationid'), copy: true, ltr: true),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                  child: _kv(c, Icons.play_circle_outline_rounded, 'بدء الجلسة', f('acctstarttime'),
                      ltr: true)),
              const SizedBox(width: 8),
              Expanded(
                  child: live
                      ? _kv(c, Icons.timer_outlined, 'مدة الجلسة', dur())
                      : _kv(c, Icons.stop_circle_outlined, 'وقت الانتهاء', f('acctstoptime'), ltr: true)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: _kv(c, Icons.download_rounded, 'تحميل', down == null ? '—' : fmtBytes(down))),
              const SizedBox(width: 8),
              Expanded(child: _kv(c, Icons.upload_rounded, 'رفع', up == null ? '—' : fmtBytes(up))),
            ]),
          ],
        ]),
      ),
    );
  }

  Widget _connValue(BuildContext c) {
    final on = acc.online;
    if (on == null) return _val('—');
    final ip = s(acc.lastSession?['framedipaddress']);
    return Row(children: [
      Container(
        width: 10,
        height: 10,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: on ? mint : Pal.of(c).sub,
          boxShadow: on ? [BoxShadow(color: mint.withOpacity(0.6), blurRadius: 8)] : null,
        ),
      ),
      const SizedBox(width: 8),
      Flexible(child: _val(on ? (ip != '—' ? 'متصل الآن • $ip' : 'متصل الآن') : 'غير متصل')),
    ]);
  }

  Widget _copyBox(BuildContext c, String label, String value) {
    final can = value != '—';
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 2, 6),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.12)),
      ),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: Colors.white.withOpacity(0.6), fontSize: 11)),
            const SizedBox(height: 1),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(value,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: 0.3)),
            ),
          ]),
        ),
        IconButton(
          tooltip: tr('نسخ'),
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
          icon: Icon(Icons.copy_rounded, size: 17, color: can ? gold : Colors.white24),
          onPressed: can
              ? () async {
                  await Clipboard.setData(ClipboardData(text: value));
                  if (c.mounted) toast(c, 'تم نسخ $label');
                }
              : null,
        ),
      ]),
    );
  }

  Widget _identity(BuildContext c, bool active) {
    final sv = acc.service, u = acc.user;
    final name = s(u['name'] ?? u['username']);
    final on = acc.online;
    final statusCol = active ? mint : coral;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0xFF14337A), Color(0xFF0A1F52)]),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: gold.withOpacity(0.5), width: 1.2),
        boxShadow: [
          BoxShadow(color: navy700.withOpacity(0.4), blurRadius: 22, offset: const Offset(0, 10))
        ],
      ),
      child: Column(children: [
        Row(children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(colors: [Color(0xFFF9DC85), gold]),
              boxShadow: [BoxShadow(color: gold.withOpacity(0.35), blurRadius: 12)],
            ),
            child: Text(name != '—' && name.isNotEmpty ? name.characters.first : '؟',
                style: const TextStyle(color: navy900, fontSize: 22, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('مرحبًا بك',
                  style: TextStyle(color: Colors.white.withOpacity(0.6), fontSize: 11.5)),
              Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
              Text(s(sv['profile_name']),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: gold, fontSize: 14.5, fontWeight: FontWeight.w800)),
            ]),
          ),
          const SizedBox(width: 10),
          Tooltip(
            message: tr('رمز QR للكرت'),
            child: Material(
              color: Colors.white.withOpacity(0.08),
              borderRadius: BorderRadius.circular(16),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => showCardQr(c, s(u['username'])),
                child: Container(
                  width: 56,
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: gold.withOpacity(0.6), width: 1.2),
                  ),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.qr_code_2_rounded, color: gold, size: 28),
                    const SizedBox(height: 1),
                    mt.Text('QR',
                        style: TextStyle(
                            color: Colors.white.withOpacity(0.85),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.5)),
                  ]),
                ),
              ),
            ),
          ),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(flex: 3, child: _copyBox(c, 'رقم الكرت', s(u['username']))),
          const SizedBox(width: 8),
          Expanded(flex: 2, child: _copyBox(c, 'ID الحساب', s(u['id']))),
        ]),
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Wrap(spacing: 8, runSpacing: 6, children: [
            pill(active ? 'الاشتراك فعّال' : 'الاشتراك غير فعّال',
                bg: statusCol.withOpacity(0.18), fg: statusCol),
            if (on != null)
              pill(on ? '● متصل الآن' : '○ غير متصل',
                  bg: on ? mint.withOpacity(0.18) : Colors.white.withOpacity(0.10),
                  fg: on ? mint : Colors.white70),
            pill('السعر: ${money(sv['price'])}',
                bg: Colors.white.withOpacity(0.10), fg: Colors.white70),
          ]),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sv = acc.service, d = acc.dash, u = acc.user;
    final st = asMap(sv['subscription_status']);
    final active = st['expiration'] != false && st['traffic'] != false;
    final days = toNum(d['remaining_days']);
    final remaining = toNum(d['remaining_traffic']);
    final used = acc.usedMonth;
    final total = (remaining != null && used != null) ? remaining + used : null;
    final double? pRem = remaining == null
        ? null
        : (total != null && total > 0
            ? (remaining / total).toDouble()
            : (remaining > 0 ? 1.0 : 0.0));
    final double? pUsed =
        used == null ? null : ((total != null && total > 0) ? (used / total).toDouble() : 0.0);
    final double? pDays = days == null ? null : (days.toDouble().clamp(0.0, 30.0) / 30.0);
    final w = MediaQuery.of(context).size.width;
    final ring = ((w - 32 - 16) / 3).clamp(92.0, 128.0).toDouble();
    final rem = splitBytes(remaining);
    final usd = splitBytes(used);
    final alerts = buildAlerts(acc, error);

    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          FadeSlide(
            index: 0,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: WalletStrip(
                balance: d['balance'] ?? u['balance'],
                onCharge: () => showChargeSheet(context, acc, (page) => _open(context, page)),
              ),
            ),
          ),
          if (alerts.isNotEmpty)
            FadeSlide(index: 0, child: Column(children: [for (final a in alerts) AlertBanner(a)])),
          FadeSlide(index: 1, child: _identity(context, active)),
          const SizedBox(height: 20),
          FadeSlide(
            index: 2,
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              RingGauge(
                size: ring,
                color: cyan,
                progress: pRem,
                value: rem[0],
                unit: rem[1],
                hint: unitHintOf(rem[1]),
                label: 'المتبقي',
              ),
              RingGauge(
                size: ring,
                color: amber,
                progress: pUsed,
                value: usd[0],
                unit: usd[1],
                hint: unitHintOf(usd[1]),
                label: 'المستهلك',
                sub: 'هذا الشهر',
              ),
              RingGauge(
                size: ring,
                color: mint,
                progress: pDays,
                value: days == null ? '—' : '${days.toInt()}',
                unit: days == null ? '' : 'يوم',
                label: 'الصلاحية',
              ),
            ]),
          ),
          const SizedBox(height: 14),
          FadeSlide(
            index: 4,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              sectionTitle(context, 'الخدمات'),
              LayoutBuilder(builder: (c, box) {
                final w = (box.maxWidth - 20) / 3;
                final tiles = <Widget>[
                  if (RCfg.flag('redeem'))
                    ServiceTile(
                        icon: Icons.credit_card_rounded,
                        label: 'شحن كرت',
                        color: gold,
                        onTap: () => _open(context, const RedeemPage())),
                  if (kPayMethods.isNotEmpty && RCfg.flag('pay'))
                    ServiceTile(
                        icon: Icons.payments_rounded,
                        label: 'دفع / تحويل',
                        color: const Color(0xFFFB923C),
                        onTap: () => _open(context, PayPage(acc: acc))),
                  if (acc.has('prm_ucp_activate') && RCfg.flag('activate'))
                    ServiceTile(
                        icon: Icons.power_settings_new_rounded,
                        label: 'تفعيل الباقة',
                        color: mint,
                        onTap: () => _open(context, ActivatePage(acc: acc))),
                  if (acc.has('prm_ucp_extend') && RCfg.flag('extend'))
                    ServiceTile(
                        icon: Icons.more_time_rounded,
                        label: 'تمديد الباقة',
                        color: cyan,
                        onTap: () => _open(context, ExtendPage(profileId: sv['profile_id']))),
                  if (acc.has('prm_ucp_change_profile') && RCfg.flag('change_package'))
                    ServiceTile(
                        icon: Icons.swap_horiz_rounded,
                        label: 'تغيير الباقة',
                        color: violet,
                        onTap: onGoPackages),
                ];
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [for (final x in tiles) SizedBox(width: w, child: x)],
                );
              }),
            ]),
          ),
          if (RCfg.flag('offers') && RCfg.offers.isNotEmpty)
            FadeSlide(
              index: 5,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                sectionTitle(context, 'العروض'),
                for (final o in RCfg.offers) OfferCard(o),
              ]),
            ),
          FadeSlide(
            index: 6,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (acc.online != null) ...[
                sectionTitle(context, 'حالة الاتصال'),
                _connectionCard(context),
              ],
              sectionTitle(context, 'بيانات الحساب'),
              Card(
                child: Column(children: [
                  _infoRow(context, Icons.event_rounded, 'تاريخ انتهاء الاشتراك', _val(s(sv['expiration'])),
                      color: cyan),
                  if (s(sv['description']) != '—') ...[
                    const Divider(),
                    _infoRow(context, Icons.info_outline_rounded, 'وصف الباقة', _val(s(sv['description']))),
                  ],
                ]),
              ),
            ]),
          ),
          const Copyright(),
        ],
      ),
    );
  }
}

// ───────────────────────── Packages ─────────────────────────

class PackagesTab extends StatefulWidget {
  final Account acc;
  final Future<void> Function() onDone;
  const PackagesTab({super.key, required this.acc, required this.onDone});
  @override
  State<PackagesTab> createState() => _PackagesTabState();
}

class _PackagesTabState extends State<PackagesTab> {
  List<Map<String, dynamic>> _pk = [];
  bool _loading = true, _busy = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final j = await api.get('packages');
      if (!mounted) return;
      setState(() {
        _pk = asList(j['data']);
        _loading = false;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _err = e.msg;
          _loading = false;
        });
      }
    }
  }

  Future<void> _change(Map<String, dynamic> p) async {
    if (!await confirm(context, 'تغيير الباقة',
        'سوف تقوم بتغيير الباقة إلى ${s(p['name'])}. هل أنت متأكد؟',
        icon: Icons.swap_horiz_rounded)) {
      return;
    }
    setState(() => _busy = true);
    try {
      final j = await api.post('service',
          {'new_service': p['id'], 'uuid': uuid4(), 'current_password': api.password});
      if (!mounted) return;
      setState(() => _busy = false);
      if (j['status'] == 200) {
        await LoanStore.clear();
        if (!mounted) return;
        toast(context, 'تم تغيير الباقة بنجاح إلى ${s(p['name'])}');
        await widget.onDone();
      } else {
        toast(context, errText(j), ok: false);
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        toast(context, e.msg, ok: false);
      }
    }
  }

  static const _grads = [
    [Color(0xFF1B4DA8), Color(0xFF0E8FA6)],
    [Color(0xFF6D28D9), Color(0xFF4F46E5)],
    [Color(0xFF047857), Color(0xFF0D9488)],
    [Color(0xFFB45309), Color(0xFFD97706)],
    [Color(0xFFBE185D), Color(0xFF9D174D)],
  ];

  Widget _infoPill(IconData i, String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.10),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(i, size: 15, color: Colors.white70),
          const SizedBox(width: 6),
          Text(text, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700)),
        ]),
      );

  Widget _currentCard(BuildContext c) {
    final sv = widget.acc.service;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: const LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0xFF0B2A5E), Color(0xFF1B4DA8)]),
        border: Border.all(color: gold.withOpacity(0.55), width: 1.4),
        boxShadow: [BoxShadow(color: navy700.withOpacity(0.35), blurRadius: 24, offset: const Offset(0, 10))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const IconBadge(Icons.workspace_premium_rounded, color: gold, size: 52),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('باقتك الحالية',
                  style: TextStyle(color: Colors.white.withOpacity(0.65), fontSize: 12.5)),
              const SizedBox(height: 2),
              Text(s(sv['profile_name']),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 21, fontWeight: FontWeight.w900, height: 1.2)),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _infoPill(Icons.event_rounded, trf('تنتهي: {}', [s(sv['expiration'])])),
          _infoPill(Icons.sell_rounded, trf('السعر: {}', [money(sv['price'])])),
        ]),
      ]),
    );
  }

  Widget _pkgCard(BuildContext c, int i, String cur, bool canChange) {
    final p = _pk[i];
    final pal = Pal.of(c);
    final isCur = '${p['id']}' == cur;
    final g = _grads[i % _grads.length];
    final desc = s(p['description']);
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: pal.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: isCur ? mint : pal.border, width: isCur ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: g),
          ),
          child: Row(children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withOpacity(0.2)),
              child: Icon(isCur ? Icons.check_rounded : Icons.speed_rounded, color: Colors.white),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(s(p['name']),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900, height: 1.25)),
            ),
            const SizedBox(width: 10),
            Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(moneyNum(p['price']),
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
                if (Cur.symbol.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Text(Cur.symbol,
                      style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
                ],
              ],
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (desc != '—') ...[
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.info_outline_rounded, size: 17, color: pal.sub),
                const SizedBox(width: 8),
                Expanded(child: Text(desc, style: TextStyle(color: pal.sub, fontSize: 13.5, height: 1.6))),
              ]),
              const SizedBox(height: 14),
            ],
            if (isCur)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 11),
                decoration: BoxDecoration(
                  color: mint.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.check_circle_rounded, color: mint, size: 19),
                  SizedBox(width: 6),
                  Text('باقتك الحالية', style: TextStyle(color: mint, fontWeight: FontWeight.w800)),
                ]),
              )
            else if (canChange)
              FilledButton(
                  onPressed: _busy ? null : () => _change(p),
                  child: const Text('تغيير إلى هذه الباقة')),
          ]),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sv = widget.acc.service;
    final cur = '${sv['profile_id']}';
    final canChange = widget.acc.has('prm_ucp_change_profile') && RCfg.flag('change_package');
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          FadeSlide(index: 0, child: _currentCard(context)),
          sectionTitle(context, 'الباقات المتاحة'),
          if (_loading)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if (_err != null) errCard(context, _err!),
          if (!_loading && _err == null && _pk.isEmpty)
            const EmptyState(Icons.layers_clear_rounded, 'لا توجد باقات متاحة'),
          if (_busy)
            const Padding(padding: EdgeInsets.only(bottom: 8), child: LinearProgressIndicator()),
          for (var i = 0; i < _pk.length; i++)
            FadeSlide(index: i + 1, child: _pkgCard(context, i, cur, canChange)),
        ],
      ),
    );
  }
}

// ───────────────────────── Usage ─────────────────────────

class MiniBars extends StatelessWidget {
  final List<num> values;
  final List<String> labels;
  const MiniBars({super.key, required this.values, required this.labels});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final mx = values.fold<num>(0, (a, b) => a > b ? a : b);
    return SizedBox(
      height: 170,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: values.length,
        itemBuilder: (c, i) {
          final v = values[i];
          final double h =
              mx == 0 ? 3.0 : (v / mx * 120).toDouble().clamp(3.0, 120.0).toDouble();
          return Tooltip(
            message: '${labels[i]}: ${fmtBytes(v)}',
            triggerMode: TooltipTriggerMode.tap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                Container(
                  width: 16,
                  height: h,
                  decoration: BoxDecoration(
                    gradient: v > 0 ? accentGrad(p, vertical: true) : null,
                    color: v > 0 ? null : p.border,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                  ),
                ),
                const SizedBox(height: 6),
                Text(labels[i], style: TextStyle(fontSize: 10, color: p.sub)),
              ]),
            ),
          );
        },
      ),
    );
  }
}

class UsageTab extends StatefulWidget {
  const UsageTab({super.key});
  @override
  State<UsageTab> createState() => _UsageTabState();
}

class _UsageTabState extends State<UsageTab> {
  String _type = 'daily';
  int _month = DateTime.now().month;
  int _year = DateTime.now().year;
  bool _loading = false;
  String? _err;
  dynamic _raw;
  List<num> _rx = [], _tx = [], _total = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  List<num> _arr(dynamic v) => v is List ? v.map((e) => toNum(e) ?? 0).toList() : <num>[];

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final j = await api.post('traffic', {
        'report_type': _type,
        'month': _month,
        'year': _year,
        'user_id': null,
      });
      final d = asMap(j['data']);
      if (!mounted) return;
      setState(() {
        _raw = j;
        _rx = _arr(d['rx']);
        _tx = _arr(d['tx']);
        _total = _arr(d['total']);
        _loading = false;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _err = e.msg;
          _loading = false;
        });
      }
    }
  }

  Widget _mini(BuildContext c, IconData i, String label, num v, Color col) {
    final p = Pal.of(c);
    return Expanded(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            IconBadge(i, color: col, size: 38),
            const SizedBox(height: 8),
            FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(fmtBytes(v),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900))),
            Text(label, style: TextStyle(fontSize: 11.5, color: p.sub)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final years = [for (var y = DateTime.now().year; y >= DateTime.now().year - 3; y--) y];
    final n = _total.length;
    final mx = n == 0 ? 1 : _total.reduce((a, b) => a > b ? a : b);
    final sum = _total.fold<num>(0, (a, b) => a + b);
    final sumDown = _tx.fold<num>(0, (a, b) => a + b);
    final sumUp = _rx.fold<num>(0, (a, b) => a + b);
    final labels = [for (var i = 1; i <= n; i++) '$i'];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        Row(children: [
          SelectChip(
              label: 'يومي',
              selected: _type == 'daily',
              onTap: () {
                setState(() => _type = 'daily');
                _load();
              }),
          const SizedBox(width: 8),
          SelectChip(
              label: 'شهري',
              selected: _type == 'monthly',
              onTap: () {
                setState(() => _type = 'monthly');
                _load();
              }),
        ]),
        const SizedBox(height: 14),
        Row(children: [
          if (_type == 'daily')
            Expanded(
              child: DropdownButtonFormField<int>(
                value: _month,
                isExpanded: true,
                borderRadius: BorderRadius.circular(16),
                decoration: InputDecoration(labelText: tr('الشهر')),
                items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text('$m'))],
                onChanged: (v) {
                  setState(() => _month = v ?? _month);
                  _load();
                },
              ),
            ),
          if (_type == 'daily') const SizedBox(width: 12),
          Expanded(
            child: DropdownButtonFormField<int>(
              value: _year,
              isExpanded: true,
              borderRadius: BorderRadius.circular(16),
              decoration: InputDecoration(labelText: tr('السنة')),
              items: [for (final y in years) DropdownMenuItem(value: y, child: Text('$y'))],
              onChanged: (v) {
                setState(() => _year = v ?? _year);
                _load();
              },
            ),
          ),
        ]),
        const SizedBox(height: 12),
        if (_loading)
          const Padding(padding: EdgeInsets.all(28), child: Center(child: CircularProgressIndicator())),
        if (_err != null) errCard(context, _err!),
        if (!_loading && _err == null && n > 0) ...[
          FadeSlide(
            index: 0,
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: accentGrad(p),
                borderRadius: BorderRadius.circular(28),
                boxShadow: [BoxShadow(color: (p.dark ? gold : navy700).withOpacity(0.3), blurRadius: 24, offset: const Offset(0, 10))],
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('إجمالي الاستهلاك',
                    style: TextStyle(color: p.onAccent.withOpacity(0.75), fontSize: 13.5)),
                Text(fmtBytes(sum),
                    style: TextStyle(
                        color: p.onAccent, fontSize: 36, fontWeight: FontWeight.w900, height: 1.2)),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          FadeSlide(
            index: 1,
            child: Row(children: [
              _mini(context, Icons.download_rounded, 'تحميل', sumDown, cyan),
              const SizedBox(width: 10),
              _mini(context, Icons.upload_rounded, 'رفع', sumUp, violet),
            ]),
          ),
          FadeSlide(
            index: 2,
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: MiniBars(values: _total, labels: labels),
              ),
            ),
          ),
          sectionTitle(context, 'التفاصيل'),
          for (var i = 0; i < n; i++)
            if (_total[i] > 0)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(
                          child: Text(
                              _type == 'daily' ? '$_year-$_month-${i + 1}' : '$_year-${i + 1}',
                              style: const TextStyle(fontWeight: FontWeight.w800))),
                      Text(fmtBytes(_total[i]), style: const TextStyle(fontWeight: FontWeight.w900)),
                    ]),
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: mx == 0 ? 0 : (_total[i] / mx).toDouble(),
                      minHeight: 8,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    const SizedBox(height: 8),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                      Text('تحميل ${fmtBytes(i < _tx.length ? _tx[i] : 0)}',
                          style: TextStyle(color: p.sub, fontSize: 12)),
                      Text('رفع ${fmtBytes(i < _rx.length ? _rx[i] : 0)}',
                          style: TextStyle(color: p.sub, fontSize: 12)),
                    ]),
                  ]),
                ),
              ),
        ],
        if (!_loading && _err == null && n == 0 && _raw != null) ...[
          const EmptyState(Icons.insights_rounded, 'لا يوجد استهلاك مسجّل لهذه الفترة'),
        ],
      ],
    );
  }
}

// ───────────────────────── Records ─────────────────────────

class RecordsTab extends StatefulWidget {
  const RecordsTab({super.key});
  @override
  State<RecordsTab> createState() => _RecordsTabState();
}

class _RecordsTabState extends State<RecordsTab> {
  String _kind = 'session';
  static const _kinds = {
    'session': 'الجلسات',
    'invoice': 'الفواتير',
    'payment': 'المدفوعات',
    'journal': 'الرصيد',
  };

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      SizedBox(
        height: 56,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          children: [
            for (final e in _kinds.entries)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: SelectChip(
                    label: e.value,
                    selected: _kind == e.key,
                    onTap: () => setState(() => _kind = e.key)),
              ),
          ],
        ),
      ),
      Expanded(child: PagedList(key: ValueKey(_kind), kind: _kind)),
    ]);
  }
}

class PagedList extends StatefulWidget {
  final String kind;
  const PagedList({super.key, required this.kind});
  @override
  State<PagedList> createState() => _PagedListState();
}

class _PagedListState extends State<PagedList> {
  final List<Map<String, dynamic>> _items = [];
  int _page = 0;
  bool _loading = false, _more = true;
  String? _err;
  dynamic _raw;

  @override
  void initState() {
    super.initState();
    _next();
  }

  Future<void> _reload() async {
    _items.clear();
    _page = 0;
    _more = true;
    await _next();
  }

  Future<void> _next() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      const count = 10;
      final j = await api.post('index/${widget.kind}', {
        'page': _page + 1,
        'count': count,
        'sortBy': widget.kind == 'session' ? 'radacctid' : 'id',
        'direction': 'desc',
      });
      final list = asList(j['data']);
      if (!mounted) return;
      setState(() {
        _raw = j;
        _page++;
        _items.addAll(list);
        final total = toNum(j['total']);
        _more = total != null ? _items.length < total : list.length >= count;
        if (list.isEmpty) _more = false;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _err = e.msg;
          _loading = false;
        });
      }
    }
  }

  Widget _mini(IconData i, String t, Color col) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(i, size: 16, color: col),
        const SizedBox(width: 4),
        Text(t, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
      ]);

  Widget _card(Map<String, dynamic> m) {
    final p = Pal.of(context);
    switch (widget.kind) {
      case 'session':
        final down = toNum(m['acctoutputoctets']) ?? 0;
        final up = toNum(m['acctinputoctets']) ?? 0;
        final dur = durationBetween(m['acctstarttime'], m['acctstoptime']);
        final live = m['acctstoptime'] == null;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                IconBadge(Icons.wifi_rounded, color: live ? mint : null, size: 40),
                const SizedBox(width: 10),
                Expanded(
                    child: Text(s(m['acctstarttime']),
                        style: const TextStyle(fontWeight: FontWeight.w800))),
                if (live) pill('جارية', bg: mint.withOpacity(0.15), fg: mint),
              ]),
              const SizedBox(height: 10),
              if (!live)
                Text('انتهت: ${s(m['acctstoptime'])}', style: TextStyle(color: p.sub, fontSize: 12.5)),
              if (dur.isNotEmpty) Text('المدة: $dur', style: TextStyle(color: p.sub, fontSize: 12.5)),
              Text('IP ${s(m['framedipaddress'])}  •  ${s(m['callingstationid'])}',
                  textDirection: TextDirection.ltr, style: TextStyle(color: p.sub, fontSize: 12)),
              const SizedBox(height: 10),
              Wrap(spacing: 16, runSpacing: 6, children: [
                _mini(Icons.download_rounded, fmtBytes(down), cyan),
                _mini(Icons.upload_rounded, fmtBytes(up), violet),
                _mini(Icons.data_usage_rounded, fmtBytes(down + up), p.accent),
              ]),
            ]),
          ),
        );
      case 'invoice':
        final paid = toNum(m['paid']) == 1;
        final mgr = isManagerInvoice(m);
        final col = mgr ? cyan : (paid ? mint : const Color(0xFFFB923C));
        final desc = mgr
            ? managerMsg(managerKind(m), managerNameOf(m))
            : s(m['description']);
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              IconBadge(
                  mgr
                      ? Icons.storefront_rounded
                      : (paid ? Icons.check_rounded : Icons.hourglass_top_rounded),
                  color: col,
                  size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('فاتورة ${s(m['invoice_number'])}',
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  if (desc != '—') Text(desc, style: const TextStyle(fontSize: 13, height: 1.5)),
                  const SizedBox(height: 4),
                  Text(
                      mgr
                          ? s(m['created_at'])
                          : '${s(m['created_at'])}  •  الاستحقاق ${s(m['due_date'])}',
                      textDirection: TextDirection.ltr,
                      style: TextStyle(color: p.sub, fontSize: 12)),
                ]),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(money(m['amount']), style: const TextStyle(fontWeight: FontWeight.w900)),
                const SizedBox(height: 4),
                pill(mgr ? 'نقطة بيع معتمدة' : (paid ? 'مدفوعة' : 'غير مدفوعة'),
                    bg: col.withOpacity(0.15), fg: col),
              ]),
            ]),
          ),
        );
      case 'payment':
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const IconBadge(Icons.payments_rounded, size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s(m['type']), style: const TextStyle(fontWeight: FontWeight.w800)),
                  if (s(m['description']) != '—')
                    Text(s(m['description']), style: const TextStyle(fontSize: 13)),
                  const SizedBox(height: 4),
                  Text('إيصال ${s(m['receipt_number'])}  •  ${s(m['created_at'])}',
                      style: TextStyle(color: p.sub, fontSize: 12)),
                ]),
              ),
              Text(money(m['amount']), style: const TextStyle(fontWeight: FontWeight.w900)),
            ]),
          ),
        );
      default:
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const IconBadge(Icons.account_balance_wallet_rounded, size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s(m['operation']), style: const TextStyle(fontWeight: FontWeight.w800)),
                  if (s(m['description']) != '—')
                    Text(s(m['description']), style: const TextStyle(fontSize: 13)),
                  const SizedBox(height: 4),
                  Text(s(m['created_at']), style: TextStyle(color: p.sub, fontSize: 12)),
                ]),
              ),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(money(m['amount']), style: const TextStyle(fontWeight: FontWeight.w900)),
                Text('الرصيد ${money(m['balance'])}', style: TextStyle(color: p.sub, fontSize: 12)),
              ]),
            ]),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          for (var i = 0; i < _items.length; i++) FadeSlide(index: i % 6, child: _card(_items[i])),
          if (_err != null) errCard(context, _err!),
          if (_loading)
            const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
          if (!_loading && _items.isEmpty && _err == null)
            const EmptyState(Icons.inbox_rounded, 'لا توجد بيانات'),
          if (!_loading && _more && _items.isNotEmpty)
            OutlinedButton(onPressed: _next, child: const Text('تحميل المزيد')),
        ],
      ),
    );
  }
}

// ───────────────────────── Service pages ─────────────────────────

class RedeemPage extends StatefulWidget {
  const RedeemPage({super.key});
  @override
  State<RedeemPage> createState() => _RedeemPageState();
}

class _RedeemPageState extends State<RedeemPage> {
  final _pin = TextEditingController();
  bool _busy = false, _ok = false;
  String? _msg;

  Future<void> _redeem() async {
    final pin = _pin.text.trim();
    if (pin.isEmpty) {
      setState(() {
        _ok = false;
        _msg = 'اكتب رقم الكرت أولًا.';
      });
      return;
    }
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final j = await api.post('redeem', {'pin': pin});
      String m;
      var ok = false;
      switch (j['status']) {
        case 200:
          ok = true;
          m = RCfg.t('card_ok', 'تم شحن الكرت {pin} بنجاح.').replaceAll('{pin}', pin);
          break;
        case -2:
          m = RCfg.t('card_wrong', 'رقم الكرت غير صحيح. تأكد من كتابته كاملًا بدون مسافات.');
          break;
        case -5:
          m = RCfg.t('card_used', 'هذا الكرت مستخدم من قبل ولا يمكن استعماله مرة أخرى.');
          break;
        case -4:
          m = RCfg.t('card_suspended', 'هذا الكرت منتهي الصلاحية أو موقوف. تواصل مع مزوّد الخدمة.');
          break;
        default:
          m = Api.msgOf(j) ?? 'تعذر إكمال العملية. حاول مرة أخرى.';
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _ok = ok;
        _msg = m;
      });
      if (ok) {
        _pin.clear();
        await LoanStore.clear();
        try {
          final sp = await SharedPreferences.getInstance();
          await sp.setInt('n_self_until', DateTime.now().millisecondsSinceEpoch + 180000);
        } catch (_) {}
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _ok = false;
          _msg = e.msg;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return PageBg(
      child: Scaffold(
        appBar: AppBar(title: const Text('شحن كرت')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const SizedBox(height: 10),
            const Center(child: IconBadge(Icons.credit_card_rounded, color: gold, size: 92)),
            const SizedBox(height: 18),
            Text('أدخل رقم الكرت لشحن رصيدك أو تفعيل باقتك',
                textAlign: TextAlign.center, style: TextStyle(color: p.sub)),
            const SizedBox(height: 22),
            TextField(
              controller: _pin,
              enabled: !_busy,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 22, letterSpacing: 3, fontWeight: FontWeight.w800),
              onSubmitted: (_) => _redeem(),
              decoration: InputDecoration(labelText: tr('رقم الكرت')),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _redeem,
              child: _busy ? busyIcon(context) : const Text('شحن'),
            ),
            if (_msg != null) banner(context, _ok, _msg!),
          ],
        ),
      ),
    );
  }
}

class ActivatePage extends StatefulWidget {
  final Account acc;
  const ActivatePage({super.key, required this.acc});
  @override
  State<ActivatePage> createState() => _ActivatePageState();
}

class _ActivatePageState extends State<ActivatePage> {
  bool _busy = false, _ok = false;
  String? _msg;

  Future<void> _go() async {
    final sv = widget.acc.service;
    final st = asMap(sv['subscription_status']);
    final warn = (st['expiration'] != false && st['traffic'] != false)
        ? '\n\nتنبيه: باقتك الحالية لا تزال فعّالة، وعند التجديد ستفقد المتبقي منها.'
        : '';
    if (!await confirm(context, 'تفعيل الباقة',
        'سيتم تفعيل ${s(sv['profile_name'])} ودفع ${money(sv['price'])} من رصيدك.$warn',
        icon: Icons.power_settings_new_rounded)) {
      return;
    }
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final j = await api.post('user/activate', {'uuid': uuid4(), 'current_password': api.password});
      if (j['status'] == 200) await LoanStore.clear();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _ok = j['status'] == 200;
        _msg = _ok ? 'تم تفعيل الباقة بنجاح' : errText(j);
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _ok = false;
          _msg = e.msg;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final sv = widget.acc.service;
    return PageBg(
      child: Scaffold(
        appBar: AppBar(title: const Text('تفعيل الباقة')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          infoTile(Icons.layers_rounded, 'الباقة', s(sv['profile_name'])),
          infoTile(Icons.sell_rounded, 'السعر', money(sv['price'])),
          infoTile(Icons.account_balance_wallet_rounded, 'رصيدك', money(widget.acc.balance)),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _go,
            child: _busy ? busyIcon(context) : const Text('تفعيل الآن'),
          ),
          if (_msg != null) banner(context, _ok, _msg!),
        ]),
      ),
    );
  }
}

class ExtendPage extends StatefulWidget {
  final dynamic profileId;
  const ExtendPage({super.key, required this.profileId});
  @override
  State<ExtendPage> createState() => _ExtendPageState();
}

class ExtOpt {
  final Map<String, dynamic> ext;
  Map<String, dynamic>? d;
  ExtOpt(this.ext);

  int? get id => toNum(ext['id'])?.toInt();
  String get name => s(d?['name'] ?? ext['name']);
  String get _txt => '${d?['name'] ?? ''} ${ext['name'] ?? ''}'.toLowerCase();
  dynamic get price => d?['price'];

  bool _has(dynamic v) {
    final n = toNum(v);
    return n != null && n != 0;
  }

  bool get isLoan => isLoanText(_txt);
  bool get hasHours => RegExp('ساع|hour').hasMatch(_txt);
  bool get hasDays => RegExp('يوم|ايام|أيام|day').hasMatch(_txt);
  bool get hasData =>
      _has(d?['traffic_amount']) ||
      _has(d?['download_amount']) ||
      _has(d?['upload_amount']) ||
      RegExp('ميجا|جيجا|بيانات|mb|gb').hasMatch(_txt);
  bool get hasUptime => _has(d?['uptime_amount']);

  String? _num(String pattern) => RegExp(pattern).firstMatch(_txt)?.group(1);

  /// أنواع الإضافة بصيغة مفهومة للعميل.
  List<String> get kinds {
    final k = <String>[];
    if (isLoan) k.add('سلفة');
    if (hasHours) k.add('ساعات');
    if (hasDays || (!hasHours && _has(d?['expiration_amount']))) k.add('أيام');
    if (hasData) k.add('بيانات');
    if (hasUptime) k.add('وقت اتصال');
    return k.isEmpty ? ['إضافة'] : k;
  }

  /// كل عنصر: [أيقونة، نص، لون]
  List<List<Object>> get chips {
    final out = <List<Object>>[];
    if (isLoan) out.add([Icons.request_quote_rounded, 'سلفة', const Color(0xFFFB923C)]);
    if (hasHours) {
      final n = _num(r'(\d+(?:\.\d+)?)\s*(?:ساعة|ساعات|hour)');
      out.add([Icons.schedule_rounded, n == null ? 'بالساعات' : '$n ساعة', cyan]);
    }
    if (hasDays || (!hasHours && _has(d?['expiration_amount']))) {
      final n = _num(r'(\d+(?:\.\d+)?)\s*(?:يوم|ايام|أيام|day)') ??
          (_has(d?['expiration_amount']) ? moneyNum(d?['expiration_amount']) : null);
      out.add([Icons.event_rounded, n == null ? 'بالأيام' : '$n يوم', mint]);
    }
    if (_has(d?['traffic_amount'])) {
      out.add([Icons.data_usage_rounded, 'بيانات: ${fmtMega(d?['traffic_amount'])}', violet]);
    } else if (hasData && !_has(d?['download_amount']) && !_has(d?['upload_amount'])) {
      final n = _num(r'(\d+(?:\.\d+)?)\s*(?:ميجا|mb)');
      final g = _num(r'(\d+(?:\.\d+)?)\s*(?:جيجا|gb)');
      out.add([
        Icons.data_usage_rounded,
        n != null ? 'بيانات: $n MB' : (g != null ? 'بيانات: $g GB' : 'رصيد بيانات'),
        violet
      ]);
    }
    if (_has(d?['download_amount'])) {
      out.add([Icons.download_rounded, 'تحميل: ${fmtMega(d?['download_amount'])}', violet]);
    }
    if (_has(d?['upload_amount'])) {
      out.add([Icons.upload_rounded, 'رفع: ${fmtMega(d?['upload_amount'])}', violet]);
    }
    if (hasUptime) {
      out.add([Icons.timer_rounded, 'وقت اتصال: ${s(d?['uptime_amount'])}', amber]);
    }
    return out;
  }
}

class _ExtendPageState extends State<ExtendPage> {
  List<ExtOpt> _opts = [];
  int? _sel;
  bool _loading = true, _busy = false, _ok = false, _loanTaken = false;
  String? _err, _msg;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final j = await api.get('extensions/${widget.profileId}');
      final list = [for (final e in asList(j['data'])) ExtOpt(e)];
      await Future.wait(list.map((o) async {
        final id = o.id;
        if (id == null) return;
        try {
          final r = await api.get('package/$id');
          o.d = asMap(r['data']);
        } catch (_) {}
      }));
      if (!mounted) return;
      setState(() {
        _opts = list;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _err = e.msg;
          _loading = false;
        });
      }
    }
  }

  ExtOpt? get _cur {
    for (final o in _opts) {
      if (o.id != null && o.id == _sel) return o;
    }
    return null;
  }

  Future<void> _go() async {
    final o = _cur;
    if (o == null || o.id == null) return;
    final loan = o.isLoan;
    final ok = loan
        ? await confirm(
            context,
            'سحب سلفة',
            '${trf('هذه باقة سلفة{}: ', [o._has(o.d?['traffic_amount']) ? trf(' بحجم {}', [fmtMega(o.d?['traffic_amount'])]) : ''])}'
                '${tr('سيُخصم هذا الحجم من الباقة التي تجددها لاحقًا. ')}'
                '${tr('سيظهر لك تنبيه في التطبيق إلى أن تجدد اشتراكك.')}',
            icon: Icons.request_quote_rounded,
            yes: 'موافق، اسحب السلفة')
        : await confirm(context, 'تمديد الباقة',
            'سيتم تمديد باقتك بـ ${o.name} ودفع ${money(o.price)} من رصيدك.',
            icon: Icons.more_time_rounded);
    if (!ok) return;
    setState(() {
      _busy = true;
      _msg = null;
      _loanTaken = false;
    });
    try {
      final j = await api.post('user/extend',
          {'profile_id': o.id, 'uuid': uuid4(), 'current_password': api.password});
      if (!mounted) return;
      final success = j['status'] == 200;
      if (success && loan) {
        await LoanStore.save({
          'name': o.name,
          'mb': o.d?['traffic_amount'],
          'at': DateTime.now().millisecondsSinceEpoch,
        });
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _ok = success;
        _loanTaken = success && loan;
        _msg = success ? 'تم شراء ${o.name} بنجاح' : errText(j);
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _ok = false;
          _loanTaken = false;
          _msg = e.msg;
        });
      }
    }
  }

  Widget _chip(List<Object> c) {
    final col = c[2] as Color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: col.withOpacity(0.14),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(c[0] as IconData, size: 14, color: col),
        const SizedBox(width: 4),
        Text(c[1] as String,
            style: TextStyle(color: col, fontSize: 11.5, fontWeight: FontWeight.w800)),
      ]),
    );
  }

  Widget _card(BuildContext context, ExtOpt o) {
    final p = Pal.of(context);
    final sel = o.id != null && o.id == _sel;
    return GestureDetector(
      onTap: o.id == null ? null : () => setState(() { _sel = o.id; _msg = null; }),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: sel ? p.accent.withOpacity(0.10) : p.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: sel ? p.accent : p.border, width: sel ? 2 : 1),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(sel ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                color: sel ? p.accent : p.sub, size: 26),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(o.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(trf('نوع الإضافة: {}', [o.kinds.map(tr).join(' + ')]),
                  style: TextStyle(color: p.sub, fontSize: 12.5)),
              if (o.chips.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: [for (final c in o.chips) _chip(c)]),
              ],
            ]),
          ),
          const SizedBox(width: 8),
          if (o.price != null)
            pill(money(o.price), bg: gold.withOpacity(0.16), fg: p.accent),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final cur = _cur;
    return PageBg(
      child: Scaffold(
        appBar: AppBar(title: const Text('تمديد الباقة')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [
                const AlertBanner(AlertData('info', Icons.touch_app_rounded, 'اختر الإضافة المناسبة',
                    'تظهر تحت كل إضافة أنواعها (ساعات، أيام، بيانات...) ومقدارها وسعرها. اختر واحدة ثم اضغط الزر في الأسفل.')),
                if (_err != null) errCard(context, _err!),
                if (_opts.isEmpty && _err == null)
                  const EmptyState(Icons.more_time_rounded, 'لا توجد إضافات متاحة لباقتك'),
                for (final o in _opts) _card(context, o),
                if (_msg != null) ...[
                  banner(context, _ok, _msg!),
                  if (_loanTaken)
                    const AlertBanner(AlertData('warn', Icons.request_quote_rounded, 'تم سحب سلفة',
                        'سيبقى تنبيه السلفة ظاهرًا في الشاشة الرئيسية إلى أن تجدد اشتراكك.')),
                ],
              ]),
        bottomNavigationBar: cur == null
            ? null
            : SafeArea(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.solid,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text('المحدد', style: TextStyle(color: p.sub, fontSize: 11.5)),
                        Text(cur.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w800)),
                        if (cur.price != null)
                          Text(money(cur.price),
                              style: TextStyle(color: p.accent, fontWeight: FontWeight.w900)),
                      ]),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: _busy ? null : _go,
                      child: _busy ? busyIcon(context) : Text(cur.isLoan ? 'سحب السلفة' : 'تمديد الآن'),
                    ),
                  ]),
                ),
              ),
      ),
    );
  }
}

// ───────────────────────── Pay / transfer ─────────────────────────

class PayPage extends StatefulWidget {
  final Account acc;
  const PayPage({super.key, required this.acc});
  @override
  State<PayPage> createState() => _PayPageState();
}

class _PayPageState extends State<PayPage> {
  final _amt = TextEditingController();
  final _ref = TextEditingController();
  final List<PlatformFile> _files = [];
  int _m = 0;

  static const _maxFiles = 5;
  static const _maxBytes = 10 * 1024 * 1024;

  String get _wa =>
      normalizePhone(kPayWhatsapp.isNotEmpty ? kPayWhatsapp : '${RCfg.support['whatsapp'] ?? ''}');

  bool _isImage(String name) {
    final e = name.split('.').last.toLowerCase();
    return ['jpg', 'jpeg', 'png', 'webp', 'gif'].contains(e);
  }

  String _mime(String name) {
    switch (name.split('.').last.toLowerCase()) {
      case 'pdf':
        return 'application/pdf';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      default:
        return 'image/jpeg';
    }
  }

  Future<void> _pick(bool pdf) async {
    try {
      final r = await FilePicker.platform.pickFiles(
        type: pdf ? FileType.custom : FileType.image,
        allowedExtensions: pdf ? ['pdf'] : null,
        allowMultiple: !pdf,
      );
      if (r == null) return;
      for (final f in r.files) {
        if (f.path == null) continue;
        if (_files.any((x) => x.path == f.path)) continue;
        if (f.size > _maxBytes) {
          if (mounted) toast(context, 'الملف ${f.name} أكبر من 10 ميجابايت', ok: false);
          continue;
        }
        if (_files.length >= _maxFiles) {
          if (mounted) toast(context, 'الحد الأقصى $_maxFiles ملفات', ok: false);
          break;
        }
        if (mounted) setState(() => _files.add(f));
      }
    } catch (_) {
      if (mounted) toast(context, 'تعذر اختيار الملف. تأكد من السماح للتطبيق بالوصول للملفات ثم حاول مرة أخرى.', ok: false);
    }
  }

  Future<void> _send() async {
    final amt = _amt.text.trim();
    final ref = _ref.text.trim();
    if (amt.isEmpty) {
      toast(context, 'اكتب المبلغ المحوَّل أولًا', ok: false);
      return;
    }
    if (_files.isEmpty) {
      toast(context, 'أرفق صورة الإيصال أو ملف PDF أولًا', ok: false);
      return;
    }
    final u = widget.acc.user;
    final cur = Cur.symbol;
    final method = kPayMethods.isEmpty ? '—' : kPayMethods[_m][0];
    final msg = 'طلب شحن رصيد\n'
        'الاسم: ${s(u['name'] ?? u['username'])}\n'
        'رقم الكرت: ${s(u['username'])}\n'
        'ID: ${s(u['id'])}\n'
        'طريقة الدفع: $method\n'
        'المبلغ: $amt${cur.isEmpty ? '' : ' $cur'}'
        '${ref.isEmpty ? '' : '\nرقم السند/العملية: $ref'}';
    try {
      await Share.shareXFiles(
        [for (final f in _files) XFile(f.path!, mimeType: _mime(f.name), name: f.name)],
        text: msg,
        subject: 'طلب شحن رصيد',
      );
    } catch (_) {
      if (mounted) toast(context, 'تعذر فتح قائمة المشاركة. حاول مرة أخرى.', ok: false);
    }
  }

  Widget _step(BuildContext c, int n, String text) {
    final p = Pal.of(c);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(shape: BoxShape.circle, gradient: accentGrad(p)),
          child: Text('$n', style: TextStyle(color: p.onAccent, fontWeight: FontWeight.w900, fontSize: 13)),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: TextStyle(color: p.sub, height: 1.6, fontSize: 13.5))),
      ]),
    );
  }

  Widget _method(BuildContext c, List<String> m) {
    final holder = m.length > 2 ? m[2] : '';
    final number = m.length > 1 ? m[1] : '';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          const IconBadge(Icons.account_balance_wallet_rounded, color: gold, size: 48),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m[0], style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(number,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900, letterSpacing: 0.5)),
              if (holder.isNotEmpty)
                Text(holder, style: TextStyle(fontSize: 12, color: Pal.of(c).sub)),
            ]),
          ),
          IconButton(
            tooltip: tr('نسخ'),
            icon: Icon(Icons.copy_rounded, color: Pal.of(c).accent),
            onPressed: number.isEmpty
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: number));
                    if (c.mounted) toast(c, 'تم نسخ الرقم');
                  },
          ),
        ]),
      ),
    );
  }

  Widget _fileRow(BuildContext c, int i) {
    final f = _files[i];
    final p = Pal.of(c);
    final img = _isImage(f.name);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.border),
      ),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: img
              ? Image.file(File(f.path!), width: 50, height: 50, fit: BoxFit.cover)
              : Container(
                  width: 50,
                  height: 50,
                  color: p.danger.withOpacity(0.12),
                  child: Icon(Icons.picture_as_pdf_rounded, color: p.danger),
                ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(f.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
            Text(fmtBytes(f.size), style: TextStyle(color: p.sub, fontSize: 12)),
          ]),
        ),
        IconButton(
          tooltip: tr('حذف'),
          icon: Icon(Icons.close_rounded, color: p.danger),
          onPressed: () => setState(() => _files.removeAt(i)),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final wa = _wa;
    return PageBg(
      child: Scaffold(
        appBar: AppBar(title: const Text('دفع / تحويل')),
        body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(kPayNote, style: const TextStyle(fontWeight: FontWeight.w800, height: 1.6)),
                const SizedBox(height: 6),
                _step(context, 1, 'حوّل المبلغ إلى أحد الحسابات أدناه.'),
                _step(context, 2, 'اكتب المبلغ، وأرفق صورة الإيصال أو ملف PDF.'),
                _step(context, 3, 'اضغط إرسال، واختر واتساب ثم اختر رقم الاستلام الظاهر في الأسفل.'),
              ]),
            ),
          ),
          sectionTitle(context, 'حسابات الدفع'),
          for (final m in kPayMethods) _method(context, m),
          sectionTitle(context, 'بيانات التحويل'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                if (kPayMethods.length > 1) ...[
                  DropdownButtonFormField<int>(
                    value: _m,
                    isExpanded: true,
                    borderRadius: BorderRadius.circular(16),
                    decoration: InputDecoration(labelText: tr('طريقة الدفع التي استعملتها')),
                    items: [
                      for (var i = 0; i < kPayMethods.length; i++)
                        DropdownMenuItem(value: i, child: Text(kPayMethods[i][0]))
                    ],
                    onChanged: (v) => setState(() => _m = v ?? _m),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _amt,
                  keyboardType: TextInputType.number,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                      labelText: Cur.symbol.isEmpty ? tr('المبلغ المحوَّل') : tr('المبلغ المحوَّل (${Cur.symbol})')),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _ref,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: tr('رقم السند / العملية (اختياري)')),
                ),
              ]),
            ),
          ),
          sectionTitle(context, 'إثبات الدفع (مطلوب)'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pick(false),
                      icon: const Icon(Icons.image_rounded),
                      label: const Text('إرفاق صورة'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pick(true),
                      icon: const Icon(Icons.picture_as_pdf_rounded),
                      label: const Text('إرفاق PDF'),
                    ),
                  ),
                ]),
                const SizedBox(height: 6),
                Text('حتى $_maxFiles ملفات، وبحد أقصى 10 ميجابايت للملف.',
                    style: TextStyle(color: p.sub, fontSize: 12)),
                for (var i = 0; i < _files.length; i++) _fileRow(context, i),
              ]),
            ),
          ),
          sectionTitle(context, 'الإرسال'),
          if (wa.isEmpty)
            const AlertBanner(AlertData('danger', Icons.error_rounded, 'رقم الاستلام غير مضبوط',
                'تواصل مع مزوّد الخدمة لإرسال الإيصال.'))
          else
            Card(
              child: ListTile(
                leading: const IconBadge(Icons.chat_rounded, color: mint, size: 44),
                title: Text('رقم واتساب الاستلام', style: TextStyle(fontSize: 12.5, color: p.sub)),
                subtitle: Text(fmtPhone(wa),
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: tr('فتح المحادثة'),
                    icon: const Icon(Icons.open_in_new_rounded, color: mint),
                    onPressed: () => openLink(context, 'https://wa.me/$wa'),
                  ),
                  IconButton(
                    tooltip: tr('نسخ'),
                    icon: Icon(Icons.copy_rounded, color: p.accent),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: '+$wa'));
                      if (context.mounted) toast(context, 'تم نسخ الرقم');
                    },
                  ),
                ]),
              ),
            ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: _send,
            icon: const Icon(Icons.send_rounded),
            label: const Text('إرسال الإيصال عبر واتساب'),
          ),
          const Copyright(),
        ]),
      ),
    );
  }
}

// ───────────────────────── Account ─────────────────────────

class AccountTab extends StatelessWidget {
  final Account acc;
  final VoidCallback onLogout;
  final Future<void> Function() onChanged;
  const AccountTab(
      {super.key, required this.acc, required this.onLogout, required this.onChanged});

  String _sup(String k) => '${RCfg.support[k] ?? ''}'.trim();
  bool _hasSupport() =>
      _sup('whatsapp').isNotEmpty || _sup('phone').isNotEmpty || _sup('telegram').isNotEmpty;

  Future<void> _edit(BuildContext c, String key, String label, bool number) async {
    final ctrl = TextEditingController();
    final v = await showDialog<String>(
      context: c,
      builder: (d) => AlertDialog(
        icon: const IconBadge(Icons.edit_rounded, size: 54),
        title: Text('تعديل $label', textAlign: TextAlign.center),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: number ? TextInputType.phone : TextInputType.text,
          textDirection: number ? TextDirection.ltr : null,
          decoration: InputDecoration(labelText: tr(label)),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(d, ctrl.text.trim()), child: const Text('حفظ')),
        ],
      ),
    );
    if (v == null || v.isEmpty) return;
    try {
      final j = await api.post('user', {'current_password': api.password, 'key': key, 'value': v});
      if (!c.mounted) return;
      if (j['status'] == 200) {
        toast(c, 'تمت العملية بنجاح');
        await onChanged();
      } else {
        toast(c, errText(j), ok: false);
      }
    } on ApiException catch (e) {
      if (c.mounted) toast(c, e.msg, ok: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final u = acc.user;
    final canEdit = acc.has('prm_ucp_change_info') && RCfg.flag('edit_info');
    final name = s(u['name'] ?? u['username']);
    Widget row(IconData i, String t, dynamic v, {String? key, bool number = false, Color? color}) =>
        ListTile(
          leading: IconBadge(i, size: 40, color: color),
          title: Text(t, style: TextStyle(fontSize: 12.5, color: p.sub)),
          subtitle: Text(s(v), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          trailing: (key != null && canEdit)
              ? IconButton(
                  icon: Icon(Icons.edit_rounded, color: p.accent),
                  onPressed: () => _edit(context, key, t, number))
              : null,
        );
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        FadeSlide(
          index: 0,
          child: Center(
            child: Column(children: [
              Container(
                width: 98,
                height: 98,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: accentGrad(p),
                  boxShadow: [BoxShadow(color: gold.withOpacity(0.3), blurRadius: 24)],
                ),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: p.dark ? navy800 : Colors.white),
                  child: Text(name.isNotEmpty && name != '—' ? name.characters.first : '؟',
                      style: TextStyle(color: p.accent, fontSize: 42, fontWeight: FontWeight.w900)),
                ),
              ),
              const SizedBox(height: 12),
              Text(name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
              const SizedBox(height: 6),
              pill('@${s(u['username'])}', bg: gold.withOpacity(0.15), fg: p.accent),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        FadeSlide(
          index: 1,
          child: Card(
            child: Column(children: [
              row(Icons.badge_rounded, 'رمز الحساب', u['id']),
              const Divider(),
              row(Icons.phone_rounded, 'رقم الهاتف', u['phone'],
                  key: 'phone', number: true, color: mint),
              const Divider(),
              row(Icons.location_on_rounded, 'العنوان', u['address'], key: 'address', color: cyan),
              const Divider(),
              row(Icons.email_rounded, 'البريد الإلكتروني', u['email'], color: violet),
              const Divider(),
              row(Icons.autorenew_rounded, 'التفعيل التلقائي من الرصيد',
                  (u['auto_renew'] == true || u['auto_renew'] == 1) ? 'مفعّل' : 'غير مفعّل'),
            ]),
          ),
        ),
        FadeSlide(
          index: 2,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            sectionTitle(context, 'الإشعارات'),
            Card(
              child: ListTile(
                leading: const IconBadge(Icons.inbox_rounded, size: 40, color: violet),
                title: const Text('صندوق الإشعارات', style: TextStyle(fontWeight: FontWeight.w800)),
                subtitle: const Text('رسائل الإدارة'),
                trailing: const Icon(Icons.chevron_left_rounded),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const InboxPage())),
              ),
            ),
            NotifSettings(acc: acc),
          ]),
        ),
        if (_hasSupport())
          FadeSlide(
            index: 2,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              sectionTitle(context, 'الدعم الفني'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Row(children: [
                    if (_sup('whatsapp').isNotEmpty)
                      ActionOrb(
                          icon: Icons.chat_rounded,
                          label: 'واتساب',
                          color: mint,
                          onTap: () => openLink(
                              context, 'https://wa.me/${normalizePhone(_sup('whatsapp'))}')),
                    if (_sup('phone').isNotEmpty)
                      ActionOrb(
                          icon: Icons.call_rounded,
                          label: 'اتصال',
                          color: cyan,
                          onTap: () => openLink(context, 'tel:${_sup('phone').replaceAll(' ', '')}')),
                    if (_sup('telegram').isNotEmpty)
                      ActionOrb(
                          icon: Icons.send_rounded,
                          label: 'تيليجرام',
                          color: violet,
                          onTap: () => openLink(
                              context, 'https://t.me/${_sup('telegram').replaceAll('@', '')}')),
                  ]),
                ),
              ),
            ]),
          ),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
              foregroundColor: p.danger, side: BorderSide(color: p.danger.withOpacity(0.5))),
          onPressed: onLogout,
          icon: const Icon(Icons.logout_rounded),
          label: const Text('تسجيل الخروج'),
        ),
        const Copyright(),
      ],
    );
  }
}
