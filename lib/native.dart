// Native services for the Creativeklux apps: saving and sharing files,
// push notifications on phones, and the tray, shortcut and notifications on
// Mac and Windows. The web app at app.creativeklux.com does the rest.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:gal/gal.dart';
// The managers' pre-nativeapi APIs: stable and documented, see each
// package's legacy.dart.
import 'package:hotkey_manager/legacy.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';

/// Where everything lives.
class Ck {
  static const appUrl = 'https://app.creativeklux.com';
  static const apiBase = 'https://api.creativeklux.com/api/creativeklux-userend';

  /// Hosts that stay inside the app. Sign-in and account-connect pages of the
  /// networks open as in-app popups so the web app gets its callback.
  static const inAppHosts = [
    'creativeklux.com',
    'facebook.com', 'instagram.com', 'google.com', 'googleusercontent.com', 'gstatic.com',
    'linkedin.com', 'x.com', 'twitter.com', 'tiktok.com', 'pinterest.com', 'threads.net',
    'threads.com', 'youtube.com', 'bsky.app', 'discord.com', 'reddit.com', 'snapchat.com',
    'appsumo.com', 'paystack.com', 'paystack.co', 'stripe.com', 'polar.sh',
  ];

  static bool get isDesktop => !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);
  static bool get isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static String get platform => kIsWeb
      ? 'web'
      : Platform.isAndroid
          ? 'android'
          : Platform.isIOS
              ? 'ios'
              : Platform.isMacOS
                  ? 'macos'
                  : Platform.isWindows
                      ? 'windows'
                      : 'linux';

  static bool isInAppHost(Uri uri) {
    final host = uri.host.toLowerCase();
    return inAppHosts.any((h) => host == h || host.endsWith('.$h'));
  }
}

// ── Saving and sharing ───────────────────────────────────────────────────────

class SavedFile {
  SavedFile(this.path, this.where);
  final String path;
  final String where; // "Photos", "Downloads" or "Files"
}

class FileSaver {
  static const _imageExt = ['png', 'jpg', 'jpeg', 'webp', 'gif', 'heic'];
  static const _videoExt = ['mp4', 'mov', 'webm', 'm4v'];

  /// Save bytes from the web app (an exported design, a video, a zip…).
  /// Phones: pictures and videos go to Photos, other files to the app's
  /// files (then shared). Desktop: the Downloads folder.
  static Future<SavedFile> save(Uint8List bytes, String name, String? mime) async {
    final fileName = _fileName(name, mime);
    final ext = fileName.split('.').last.toLowerCase();

    if (Ck.isMobile && (_imageExt.contains(ext) || _videoExt.contains(ext))) {
      if (!await Gal.hasPermission(toAlbum: true)) {
        await Gal.requestPermission(toAlbum: true);
      }
      final tmp = File('${(await getTemporaryDirectory()).path}/$fileName');
      await tmp.writeAsBytes(bytes, flush: true);
      if (_videoExt.contains(ext)) {
        await Gal.putVideo(tmp.path, album: 'Creativeklux');
      } else {
        await Gal.putImage(tmp.path, album: 'Creativeklux');
      }
      return SavedFile(tmp.path, 'Photos');
    }

    final dir = Ck.isDesktop
        ? (await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory())
        : await getApplicationDocumentsDirectory();
    final file = await _unique(dir, fileName);
    await file.writeAsBytes(bytes, flush: true);
    return SavedFile(file.path, Ck.isDesktop ? 'Downloads' : 'Files');
  }

  /// A file the web app links to (when it couldn't hand over the bytes).
  static Future<SavedFile> saveUrl(String url, String name) async {
    final res = await http.get(Uri.parse(url));
    if (res.statusCode >= 400) {
      throw Exception('Download failed (${res.statusCode})');
    }
    final fallback = Uri.parse(url).pathSegments.isNotEmpty ? Uri.parse(url).pathSegments.last : 'creativeklux-file';
    return save(res.bodyBytes, name.isNotEmpty ? name : fallback, res.headers['content-type']);
  }

  static Future<void> shareFile(String path, {String? text}) =>
      SharePlus.instance.share(ShareParams(files: [XFile(path)], text: text));

  static Future<void> shareText({String? title, String? text, String? url}) => SharePlus.instance.share(
        ShareParams(title: title, text: [text, url].where((s) => s != null && s.isNotEmpty).join('\n')),
      );

  static String _fileName(String name, String? mime) {
    var n = name.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '-');
    if (n.isEmpty) n = 'creativeklux-${DateTime.now().millisecondsSinceEpoch}';
    if (!n.contains('.')) {
      final ext = switch ((mime ?? '').split(';').first) {
        'image/png' => 'png',
        'image/jpeg' => 'jpg',
        'image/webp' => 'webp',
        'image/gif' => 'gif',
        'video/mp4' => 'mp4',
        'video/webm' => 'webm',
        'application/pdf' => 'pdf',
        'application/zip' => 'zip',
        'text/html' => 'html',
        _ => 'bin',
      };
      n = '$n.$ext';
    }
    return n;
  }

  static Future<File> _unique(Directory dir, String name) async {
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var file = File('${dir.path}${Platform.pathSeparator}$name');
    var i = 1;
    while (await file.exists()) {
      file = File('${dir.path}${Platform.pathSeparator}$base ($i)$ext');
      i++;
    }
    return file;
  }
}

// ── Notifications ────────────────────────────────────────────────────────────

/// Signed-in state shared with the services: the web app's token, passed
/// over the bridge whenever it changes.
class Session {
  static String? token;
  static final changes = StreamController<String?>.broadcast();

  static void set(String? value) {
    if (value == token) return;
    final before = token;
    token = (value == null || value.isEmpty) ? null : value;
    changes.add(token);
    if (before != null && token == null) {
      Push.unregister(before);
    } else if (token != null) {
      Push.register();
    }
  }

  static Map<String, String> headers([String? t]) => {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        if ((t ?? token) != null) 'Authorization': 'Bearer ${t ?? token}',
      };
}

/// Opens a link inside the app; set by the web shell.
typedef OpenLink = void Function(String url);

class Notifier {
  static final _local = FlutterLocalNotificationsPlugin();
  static OpenLink? onOpen;
  static bool _ready = false;

  static Future<void> init() async {
    if (_ready || kIsWeb) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
      macOS: DarwinInitializationSettings(),
      windows: WindowsInitializationSettings(
        appName: 'Creativeklux',
        appUserModelId: 'com.creativeklux.app',
        guid: '6f1b7f4e-3c2a-4b8e-9d51-1447e6c0ffee',
      ),
    );
    await _local.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: (r) {
        final url = r.payload;
        if (url != null && url.isNotEmpty) {
          DesktopShell.show();
          onOpen?.call(url);
        }
      },
    );
    _ready = true;
  }

  static Future<void> show(int id, String title, String body, String? url) async {
    await init();
    await _local.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails('ck_updates', 'Creativeklux updates',
            importance: Importance.high, priority: Priority.high),
        iOS: DarwinNotificationDetails(),
        macOS: DarwinNotificationDetails(),
        windows: WindowsNotificationDetails(),
      ),
      payload: url,
    );
  }
}

/// Phones: Firebase Cloud Messaging. The device token is registered with
/// the Creativeklux API while someone is signed in, and removed on sign-out.
/// Without the Firebase config files the app runs without push.
class Push {
  static bool _enabled = false;
  static String? _deviceToken;

  static Future<void> init() async {
    if (!Ck.isMobile) return;
    try {
      await Firebase.initializeApp();
    } catch (e) {
      debugPrint('Push off: Firebase is not configured ($e)');
      return;
    }
    _enabled = true;
    final fm = FirebaseMessaging.instance;
    await fm.requestPermission(alert: true, badge: true, sound: true);
    await fm.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);
    _deviceToken = await fm.getToken();
    fm.onTokenRefresh.listen((t) {
      _deviceToken = t;
      register();
    });

    // Shown in-app while open (Android doesn't show it by itself).
    FirebaseMessaging.onMessage.listen((m) {
      if (Platform.isAndroid && m.notification != null) {
        Notifier.show(m.hashCode, m.notification!.title ?? 'Creativeklux', m.notification!.body ?? '',
            m.data['url'] as String?);
      }
    });
    FirebaseMessaging.onMessageOpenedApp.listen(_open);
    final initial = await fm.getInitialMessage();
    if (initial != null) _open(initial);
  }

  static void _open(RemoteMessage m) {
    final url = m.data['url'] as String?;
    if (url != null && url.isNotEmpty) Notifier.onOpen?.call(url);
  }

  static Future<void> register() async {
    if (!_enabled || _deviceToken == null || Session.token == null) return;
    try {
      final info = await PackageInfo.fromPlatform();
      await http.post(
        Uri.parse('${Ck.apiBase}/devices'),
        headers: Session.headers(),
        body: jsonEncode({'token': _deviceToken, 'platform': Ck.platform, 'app_version': info.version}),
      );
    } catch (e) {
      debugPrint('Device registration failed: $e');
    }
  }

  static Future<void> unregister(String signedOutToken) async {
    if (!_enabled || _deviceToken == null) return;
    try {
      await http.delete(
        Uri.parse('${Ck.apiBase}/devices'),
        headers: Session.headers(signedOutToken),
        body: jsonEncode({'token': _deviceToken}),
      );
    } catch (_) {}
  }
}

// ── Desktop: tray, shortcut, notifications ───────────────────────────────────

class DesktopShell with TrayListener, WindowListener {
  DesktopShell._();
  static final instance = DesktopShell._();
  static Timer? _poll;

  /// Window, tray icon, global shortcut and the notification check.
  static Future<void> init() async {
    if (!Ck.isDesktop) return;
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        title: 'Creativeklux',
        size: Size(1400, 900),
        minimumSize: Size(1024, 680),
        center: true,
        backgroundColor: Color(0xFFFFFFFF),
      ),
      () async {
        await windowManager.show();
        await windowManager.focus();
      },
    );
    // Closing the window keeps Creativeklux running in the tray, so
    // notifications keep arriving. Quit from the tray menu.
    await windowManager.setPreventClose(true);
    windowManager.addListener(instance);

    await trayManager.setIcon(Platform.isWindows ? 'assets/tray/tray.ico' : 'assets/tray/tray_template.png',
        isTemplate: Platform.isMacOS);
    await trayManager.setToolTip('Creativeklux');
    await trayManager.setContextMenu(Menu(items: [
      MenuItem(key: 'open', label: 'Open Creativeklux'),
      MenuItem.separator(),
      MenuItem(key: '/creatives', label: 'Creative Studio'),
      MenuItem(key: '/magic-studio', label: 'Magic Studio'),
      MenuItem(key: '/smart-inbox', label: 'Smart Inbox'),
      MenuItem(key: '/social-content', label: 'Social Content'),
      MenuItem.separator(),
      MenuItem(key: 'quit', label: 'Quit Creativeklux'),
    ]));
    trayManager.addListener(instance);

    // Ctrl+Shift+K on Windows, Cmd+Shift+K on Mac: show or hide the app.
    await hotKeyManager.unregisterAll();
    await hotKeyManager.register(
      HotKey(
        key: PhysicalKeyboardKey.keyK,
        modifiers: [Platform.isMacOS ? HotKeyModifier.meta : HotKeyModifier.control, HotKeyModifier.shift],
        scope: HotKeyScope.system,
      ),
      keyDownHandler: (_) async {
        if (await windowManager.isVisible() && await windowManager.isFocused()) {
          await windowManager.hide();
        } else {
          await show();
        }
      },
    );

    await Notifier.init();
    _poll = Timer.periodic(const Duration(seconds: 60), (_) => _checkNotifications());
    Session.changes.stream.listen((t) {
      if (t != null) _checkNotifications();
    });
  }

  static Future<void> show() async {
    if (!Ck.isDesktop) return;
    await windowManager.show();
    await windowManager.focus();
  }

  /// New unread notifications since the last check become desktop
  /// notifications. The first check after starting only remembers where
  /// things are, so old notifications don't all pop up at once.
  static Future<void> _checkNotifications() async {
    final token = Session.token;
    if (token == null) return;
    try {
      final res = await http.get(Uri.parse('${Ck.apiBase}/notifications?per_page=10'), headers: Session.headers());
      if (res.statusCode != 200) return;
      final items = _items(jsonDecode(res.body));
      if (items.isEmpty) return;

      final prefs = await SharedPreferences.getInstance();
      final lastSeen = prefs.getInt('ck_last_notification_id');
      final newest = items.map((n) => _id(n)).fold<int>(0, (a, b) => b > a ? b : a);
      await prefs.setInt('ck_last_notification_id', newest);
      if (lastSeen == null) return;

      final fresh = items.where((n) => _id(n) > lastSeen && n['read_at'] == null).toList()
        ..sort((a, b) => _id(a).compareTo(_id(b)));
      for (final n in fresh.take(3)) {
        await Notifier.show(
          _id(n),
          (n['title'] ?? 'Creativeklux').toString(),
          (n['body'] ?? n['message'] ?? '').toString(),
          (n['url'] ?? n['link'] ?? n['action_url'])?.toString(),
        );
      }
    } catch (e) {
      debugPrint('Notification check failed: $e');
    }
  }

  static List<Map<String, dynamic>> _items(dynamic json) {
    dynamic list = json;
    for (final key in ['data', 'notifications', 'data']) {
      if (list is Map && list[key] != null) list = list[key];
    }
    if (list is! List) return [];
    return list.whereType<Map>().map((m) => m.cast<String, dynamic>()).toList();
  }

  static int _id(Map<String, dynamic> n) => int.tryParse('${n['id']}') ?? 0;

  // ── listeners ──

  @override
  void onWindowClose() async {
    if (await windowManager.isPreventClose()) {
      await windowManager.hide();
    }
  }

  @override
  void onTrayIconMouseDown() => show();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem item) async {
    switch (item.key) {
      case 'open':
        await show();
      case 'quit':
        _poll?.cancel();
        await hotKeyManager.unregisterAll();
        await windowManager.setPreventClose(false);
        await windowManager.destroy();
      default:
        await show();
        Notifier.onOpen?.call('${Ck.appUrl}${item.key}');
    }
  }
}
