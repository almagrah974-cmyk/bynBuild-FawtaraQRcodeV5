// إشعارات الهاتف: استهلاك البيانات، وتنبيهات التفعيل والانتهاء، ورسائل الإدارة.
// تعمل في الخلفية كل 15 دقيقة تقريبًا (قيد من أندرويد) حتى لو كان التطبيق مغلقًا.

import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart' as wm;

import 'main.dart';

final FlutterLocalNotificationsPlugin _fln = FlutterLocalNotificationsPlugin();
bool _flnReady = false;

class Notifier {
  static const _usageId = 1;
  static String lastError = '';

  static Future<void> init() async {
    if (_flnReady) return;
    const settings = InitializationSettings(android: AndroidInitializationSettings('ic_notify'));
    await _fln.initialize(settings);
    _flnReady = true;
  }

  static AndroidFlutterLocalNotificationsPlugin? _android() =>
      _fln.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  static Future<void> requestPermission() async {
    try {
      await init();
      await _android()?.requestNotificationsPermission();
    } catch (_) {}
  }

  static Future<bool> enabled() async {
    try {
      await init();
      return (await _android()?.areNotificationsEnabled()) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// يعرض الإشعار، وإن فشلت الأيقونة المخصصة يجرّب أيقونة التطبيق.
  static Future<void> _showSafe(int id, String title, String body,
      AndroidNotificationDetails Function(String? icon) build) async {
    try {
      await init();
      await _fln.show(id, title, body, NotificationDetails(android: build(null)));
      lastError = '';
    } catch (e) {
      lastError = '$e';
      try {
        await _fln.show(id, title, body, NotificationDetails(android: build('@mipmap/ic_launcher')));
        lastError = '';
      } catch (e2) {
        lastError = '$e2';
      }
    }
  }

  static Future<void> showUsage(String title, String body) => _showSafe(
        _usageId,
        title,
        body,
        (icon) => AndroidNotificationDetails(
          'fawtara_usage',
          tr('استهلاك البيانات'),
          channelDescription: tr('عرض المتبقي والمستهلك من باقتك'),
          importance: Importance.low,
          priority: Priority.low,
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
          showWhen: false,
          icon: icon,
          color: const Color(0xFF0F2A5E),
          largeIcon: icon == null ? const DrawableResourceAndroidBitmap('ic_notify_large') : null,
          styleInformation: BigTextStyleInformation(body),
        ),
      );

  static Future<void> cancelAll() async {
    try {
      await init();
      await _fln.cancelAll();
    } catch (_) {}
  }

  static Future<void> cancelUsage() async {
    try {
      await init();
      await _fln.cancel(_usageId);
    } catch (_) {}
  }

  static Future<void> _high(int id, String channel, String channelName, String title, String body) =>
      _showSafe(
        id,
        title,
        body,
        (icon) => AndroidNotificationDetails(
          channel,
          channelName,
          importance: Importance.high,
          priority: Priority.high,
          icon: icon,
          color: const Color(0xFF0F2A5E),
          largeIcon: icon == null ? const DrawableResourceAndroidBitmap('ic_notify_large') : null,
          styleInformation: BigTextStyleInformation(body),
        ),
      );

  static Future<void> alert(int id, String title, String body) =>
      _high(id, 'fawtara_alerts', tr('تنبيهات الاشتراك'), title, body);

  static Future<void> admin(int id, String title, String body) =>
      _high(id, 'fawtara_admin', tr('رسائل الإدارة'), title, body);

  /// إشعار تجريبي مع تشخيص بسيط للعميل.
  static Future<String> test() async {
    try {
      await init();
      await requestPermission();
      if (!await enabled()) {
        return tr('إشعارات التطبيق مغلقة من إعدادات الهاتف. افتح إعدادات الهاتف ثم التطبيقات ثم Fawtara ثم الإشعارات وفعّلها.');
      }
      await alert(9, 'Fawtara', tr('هذا إشعار تجريبي. إن رأيته فالإشعارات تعمل.'));
      if (lastError.isNotEmpty) return trf('تعذر عرض الإشعار: {}', [lastError]);
      return tr('تم إرسال الإشعار التجريبي، تحقق من شريط الإشعارات.');
    } catch (e) {
      return trf('تعذر عرض الإشعار: {}', ['$e']);
    }
  }
}

String _dayPhrase(int d) =>
    d == 1 ? tr('يوم واحد') : (d == 2 ? tr('يومين') : trf('{} أيام', ['$d']));

/// إشعارات مبنية على بيانات حساب العميل (تعمل من التطبيق ومن الخلفية).
class AccountNotifier {
  static Future<void> process({
    required Map<String, dynamic> dash,
    required Map<String, dynamic> service,
    num? usedMonth,
    List<Map<String, dynamic>>? invoices,
  }) async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final usageOn = p.getBool('n_usage') ?? true;
    final alertsOn = p.getBool('n_alerts') ?? true;
    final user = p.getString('usr') ?? '';
    final remaining = toNum(dash['remaining_traffic']);
    final days = toNum(dash['remaining_days']);
    final exp = '${service['expiration'] ?? ''}';
    final st = asMap(service['subscription_status']);
    final profile = s(service['profile_name']);

    if (usageOn) {
      final lines = <String>[
        '${tr('المتبقي')}: ${remaining == null ? '—' : fmtBytes(remaining)}',
        if (usedMonth != null) '${tr('المستهلك')} (${tr('هذا الشهر')}): ${fmtBytes(usedMonth)}',
        if (days != null) '${tr('الصلاحية')}: ${days.toInt()} ${tr('يوم')}',
      ];
      await Notifier.showUsage('Fawtara • $profile', lines.join('\n'));
    } else {
      await Notifier.cancelUsage();
    }

    // شحن رصيد من نقطة بيع معتمدة: زيادة رصيد الحساب
    final bal = toNum(dash['balance']);
    if (bal != null) {
      final balKey = 'n_last_bal_$user';
      final lastS = p.getString(balKey);
      final last = lastS == null ? null : num.tryParse(lastS);
      final selfUntil = p.getInt('n_self_until') ?? 0;
      final selfNow = DateTime.now().millisecondsSinceEpoch < selfUntil;
      if (last != null && bal > last && !selfNow) {
        final title = tr('تم شحن رصيدك');
        final body = trf('تم شحن حسابك بمبلغ {} من نقطة بيع معتمدة خاصة بالشبكة. رصيدك الآن {}.',
            [money(bal - last), money(bal)]);
        if (alertsOn) await Notifier.alert(30, title, body);
        await Inbox.addLocal('bal_${DateTime.now().millisecondsSinceEpoch}', title, body);
      }
      if (lastS != '$bal') await p.setString(balKey, '$bal');
    }

    if (!alertsOn) return;
    final sent = (p.getStringList('n_sent_$user') ?? <String>[]).toList();
    var changed = false;
    Future<void> once(String key, int id, String title, String body) async {
      if (sent.contains(key)) return;
      await Notifier.alert(id, title, body);
      sent.add(key);
      changed = true;
    }

    // تفعيل / تجديد بواسطة الوكيل (صاحب المحل): فواتير جديدة من نوع رصيد الوكيل
    if (invoices != null) {
      final mgr = invoices.where(isManagerInvoice).toList();
      final ids = mgr.map((m) => '${m['id'] ?? m['invoice_number']}').toList();
      final initKey = 'n_inv_init_$user';
      final seenKey = 'n_inv_sent_$user';
      if (!(p.getBool(initKey) ?? false)) {
        await p.setBool(initKey, true);
        await p.setStringList(seenKey, ids);
      } else {
        final seen = (p.getStringList(seenKey) ?? <String>[]).toList();
        var n = 0;
        for (final m in mgr.take(10)) {
          final id = '${m['id'] ?? m['invoice_number']}';
          if (seen.contains(id)) continue;
          seen.add(id);
          if (n < 3) {
            final kind = managerKind(m);
            final title = managerTitle(kind);
            final body = managerMsg(kind, managerNameOf(m));
            await Notifier.alert(20 + n, title, body);
            await Inbox.addLocal('inv_$id', title, body);
            n++;
          }
        }
        if (n > 0) {
          sent.add('renew_$exp');
          changed = true;
        }
        await p.setStringList(seenKey, seen.length > 80 ? seen.sublist(seen.length - 80) : seen);
      }
    }

    // تفعيل / تجديد: تقدّم تاريخ الانتهاء
    final cur = parseDt(exp);
    final last = parseDt(p.getString('n_last_exp_$user'));
    if (cur != null) {
      if (last != null && cur.isAfter(last.add(const Duration(hours: 12)))) {
        await once('renew_$exp', 11, tr('تم تفعيل اشتراكك'),
            trf('تم تفعيل باقة {} بنجاح، وينتهي اشتراكك في {}.', [profile, exp]));
      }
      if (p.getString('n_last_exp_$user') != exp) await p.setString('n_last_exp_$user', exp);
    }
    if (st['expiration'] == false) {
      await once('expired_$exp', 12, tr('انتهى اشتراكك'),
          tr('باقة الإنترنت منتهية الصلاحية، جدّد اشتراكك لاستعادة الخدمة.'));
    }
    if (st['traffic'] == false) {
      await once('traffic_$exp', 13, tr('استُهلكت الباقة بالكامل'),
          tr('انتهى حجم الباقة، جدّد أو مدّد اشتراكك لمتابعة التصفح.'));
    }
    if (days != null && days >= 0 && days <= 3 && st['expiration'] != false) {
      final d = days.toInt();
      await once(
          'soon_${exp}_$d',
          14,
          tr('اقترب موعد الانتهاء'),
          d == 0
              ? tr('ينتهي اشتراكك اليوم، جدّد باقتك لتجنب الانقطاع.')
              : trf('ينتهي اشتراكك خلال {}، جدّد باقتك لتجنب الانقطاع.', [_dayPhrase(d)]));
    }
    if (changed) {
      await p.setStringList('n_sent_$user', sent.length > 60 ? sent.sublist(sent.length - 60) : sent);
    }
  }
}

/// صندوق رسائل الإدارة (تأتي من ملف الإعدادات البعيد وتُحفظ على الجهاز).
class Inbox {
  static final ValueNotifier<int> unread = ValueNotifier<int>(0);

  /// كل حساب له صندوقه الخاص (المفاتيح تحمل اسم المستخدم النشط).
  static Future<String> _u() async {
    final p = await SharedPreferences.getInstance();
    return (p.getString('usr') ?? '').trim().toLowerCase();
  }

  static Future<List<Map<String, dynamic>>> all() async {
    try {
      final p = await SharedPreferences.getInstance();
      final u = await _u();
      if (u.isEmpty) return [];
      final raw = p.getString('inbox_$u');
      if (raw == null) return [];
      final j = jsonDecode(raw);
      return j is List ? asList(j) : [];
    } catch (_) {
      return [];
    }
  }

  static Future<Set<String>> readIds() async {
    final p = await SharedPreferences.getInstance();
    final u = await _u();
    return (p.getStringList('inbox_read_$u') ?? <String>[]).toSet();
  }

  static Future<void> refreshBadge() async {
    final list = await all();
    final read = await readIds();
    unread.value = list.where((m) => !read.contains('${m['id']}')).length;
  }

  /// يضيف رسالة محلية (حدث في الحساب) إلى الصندوق كغير مقروءة.
  static Future<void> addLocal(String id, String title, String body) async {
    try {
      final p = await SharedPreferences.getInstance();
      final u = await _u();
      if (u.isEmpty) return;
      final list = await all();
      if (list.any((m) => '${m['id']}' == id)) return;
      String two(int v) => v.toString().padLeft(2, '0');
      final n = DateTime.now();
      final date = '${n.year}-${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}';
      final merged = <Map<String, dynamic>>[
        {'id': id, 'title': title, 'body': body, 'date': date, 'local': true},
        ...list,
      ];
      await p.setString('inbox_$u', jsonEncode(merged.take(100).toList()));
      await refreshBadge();
    } catch (_) {}
  }

  static Future<void> markAllRead() async {
    final p = await SharedPreferences.getInstance();
    final u = await _u();
    final list = await all();
    await p.setStringList('inbox_read_$u', list.map((m) => '${m['id']}').toList());
    unread.value = 0;
  }

  /// يدمج الرسائل الجديدة من الإعدادات، ويعيد الجديد منها (لإشعارها).
  static Future<List<Map<String, dynamic>>> sync(String username) async {
    final p = await SharedPreferences.getInstance();
    final u = await _u();
    if (u.isEmpty) return <Map<String, dynamic>>[];
    final raw = RCfg.data['notifications'];
    final list = await all();
    final have = list.map((m) => '${m['id']}').toSet();
    final fresh = <Map<String, dynamic>>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        final id = '${m['id'] ?? ''}'.trim();
        if (id.isEmpty || have.contains(id)) continue;
        if ('${m['title'] ?? ''}${m['body'] ?? ''}'.trim().isEmpty) continue;
        final to = m['to'];
        if (to is List && to.isNotEmpty) {
          final names = to.map((x) => '$x'.trim().toLowerCase()).toList();
          if (!names.contains(username.toLowerCase())) continue;
        }
        m['id'] = id;
        fresh.add(m);
      }
    }
    if (fresh.isEmpty) {
      await refreshBadge();
      return fresh;
    }
    final merged = [...fresh, ...list];
    merged.sort((a, b) => '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'));
    await p.setString('inbox_$u', jsonEncode(merged.take(100).toList()));
    // أول مزامنة لهذا الحساب: الرسائل القديمة تُعتبر مقروءة ولا تُرسل كإشعارات.
    final first = !(p.getBool('inbox_init_$u') ?? false);
    if (first) {
      final read = await readIds();
      read.addAll(fresh.map((m) => '${m['id']}'));
      await p.setStringList('inbox_read_$u', read.toList());
      await p.setBool('inbox_init_$u', true);
      await refreshBadge();
      return <Map<String, dynamic>>[];
    }
    await p.setBool('inbox_init_$u', true);
    await refreshBadge();
    return fresh;
  }
}

/// المهمة الخلفية.
class BgJob {
  static Future<void> run() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    appLang.value = p.getString('lang') == 'en' ? 'en' : 'ar';
    try {
      await ServerConfig.init();
    } catch (_) {}
    final user = p.getString('usr') ?? '';
    if (user.isEmpty) {
      // لا يوجد حساب مسجّل دخوله: لا إشعارات ولا مزامنة.
      await Notifier.cancelAll();
      return;
    }
    await Notifier.init();

    try {
      final fresh = await Inbox.sync(user);
      if (fresh.isNotEmpty && (p.getBool('n_admin') ?? true)) {
        var i = 0;
        for (final m in fresh.take(5)) {
          final title = '${m['title'] ?? ''}'.trim();
          final body = '${m['body'] ?? ''}'.trim();
          await Notifier.admin(100 + i++, title.isEmpty ? 'Fawtara' : title, body);
        }
      }
    } catch (_) {}

    final pwd = p.getString('pwd') ?? '';
    if (user.isEmpty || pwd.isEmpty) return;
    final base = ServerConfig.server.isNotEmpty
        ? ServerConfig.server
        : Api.normalize(p.getString('srv') ?? '');
    if (base.isEmpty) return;
    api.base = base;
    try {
      await api.login(user, pwd);
      final r = await Future.wait([api.get('dashboard'), api.get('service')]);
      num? used;
      try {
        final now = DateTime.now();
        final j = await api.post('traffic', {
          'report_type': 'daily',
          'month': now.month,
          'year': now.year,
          'user_id': null,
        });
        final tot = asMap(j['data'])['total'];
        if (tot is List) used = tot.fold<num>(0, (x, e) => x + (toNum(e) ?? 0));
      } catch (_) {}
      List<Map<String, dynamic>>? inv;
      try {
        final j = await api.post('index/invoice', {
          'page': 1,
          'count': 10,
          'sortBy': 'id',
          'direction': 'desc',
        });
        inv = asList(j['data']);
      } catch (_) {}
      await AccountNotifier.process(
          dash: asMap(r[0]['data']), service: asMap(r[1]['data']), usedMonth: used, invoices: inv);
    } catch (_) {}
  }
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  wm.Workmanager().executeTask((task, inputData) async {
    try {
      await BgJob.run();
    } catch (_) {}
    return true;
  });
}

class Bg {
  static Future<void> register() async {
    try {
      await wm.Workmanager().initialize(callbackDispatcher, isInDebugMode: false);
      await wm.Workmanager().registerPeriodicTask(
        'fawtara_bg',
        'fawtara_check',
        frequency: const Duration(minutes: 15),
        constraints: wm.Constraints(networkType: wm.NetworkType.connected),
      );
    } catch (_) {}
  }
}
