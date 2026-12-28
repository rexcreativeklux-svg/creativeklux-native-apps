// The Creativeklux web app inside a native window, plus the bridge that lets
// it save files, share and sign in to the networks like a native app.

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';

import 'native.dart';

const _brand = Color(0xFF1447E6);

/// Runs at the start of every page. It hands the app the sign-in token when
/// it changes, turns downloads (including blob: and data: links made by the
/// editor's exports) into native saves, and routes navigator.share to the
/// native share sheet. The web app needs no changes for any of this.
const _bridgeJs = r'''
(function () {
  if (window.__ckNative) return;
  window.__ckNative = true;
  var call = function (name, payload) {
    try { return window.flutter_inappwebview.callHandler(name, payload); } catch (e) { return null; }
  };
  window.creativekluxApp = { native: true, platform: '__PLATFORM__' };

  var last = undefined;
  var checkToken = function () {
    var t = null;
    try { t = localStorage.getItem('token'); } catch (e) {}
    if (t !== last) { last = t; call('ckAuth', { token: t }); }
  };
  setInterval(checkToken, 1500);
  window.addEventListener('storage', checkToken);
  document.addEventListener('DOMContentLoaded', checkToken);

  var isDownload = function (a) {
    var href = (a && a.href) || '';
    return a && (a.hasAttribute('download') || href.indexOf('blob:') === 0 || href.indexOf('data:') === 0);
  };
  var save = function (href, name) {
    fetch(href).then(function (r) { return r.blob(); }).then(function (b) {
      var reader = new FileReader();
      reader.onload = function () {
        call('ckSave', { name: name || '', mime: b.type || '', data: String(reader.result).split(',')[1] || '' });
      };
      reader.readAsDataURL(b);
    }).catch(function () { call('ckSave', { url: href, name: name || '' }); });
  };
  document.addEventListener('click', function (e) {
    var a = e.target && e.target.closest ? e.target.closest('a') : null;
    if (!isDownload(a)) return;
    e.preventDefault();
    e.stopPropagation();
    save(a.href, a.getAttribute('download'));
  }, true);
  var nativeClick = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function () {
    if (isDownload(this)) { save(this.href, this.getAttribute('download')); return; }
    return nativeClick.apply(this, arguments);
  };

  navigator.share = function (data) {
    data = data || {};
    return Promise.resolve(call('ckShare', { title: data.title || '', text: data.text || '', url: data.url || '' }));
  };
  navigator.canShare = function () { return true; };
})();
''';

class WebShell extends StatefulWidget {
  const WebShell({super.key});

  @override
  State<WebShell> createState() => _WebShellState();
}

class _WebShellState extends State<WebShell> {
  InAppWebViewController? _web;
  PullToRefreshController? _refresh;
  double _progress = 0;
  bool _offline = false;
  final _messenger = GlobalKey<ScaffoldMessengerState>();

  static final _settings = InAppWebViewSettings(
    javaScriptEnabled: true,
    javaScriptCanOpenWindowsAutomatically: true,
    supportMultipleWindows: true,
    allowsInlineMediaPlayback: true,
    mediaPlaybackRequiresUserGesture: false,
    allowFileAccessFromFileURLs: false,
    useOnDownloadStart: true,
    useShouldOverrideUrlLoading: true,
    thirdPartyCookiesEnabled: true,
    sharedCookiesEnabled: true,
    isInspectable: kDebugMode,
    // Google refuses sign-in inside app web views that announce themselves,
    // so pages see the platform's normal browser.
    applicationNameForUserAgent: 'CreativekluxApp',
    userAgent: _userAgent(),
  );

  static String _userAgent() {
    if (kIsWeb) return '';
    if (Platform.isAndroid) {
      return 'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
    }
    if (Platform.isIOS) {
      return 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Mobile/15E148 Safari/604.1';
    }
    if (Platform.isMacOS) {
      return 'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15';
    }
    return 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0';
  }

  @override
  void initState() {
    super.initState();
    if (Ck.isMobile) {
      _refresh = PullToRefreshController(
        settings: PullToRefreshSettings(color: _brand),
        onRefresh: () async => _web?.reload(),
      );
    }
    Notifier.onOpen = _openInApp;
  }

  void _openInApp(String url) {
    final uri = Uri.tryParse(url.startsWith('/') ? '${Ck.appUrl}$url' : url);
    if (uri == null) return;
    _web?.loadUrl(urlRequest: URLRequest(url: WebUri.uri(uri)));
  }

  void _toast(String text, {String? action, VoidCallback? onAction}) {
    _messenger.currentState?.hideCurrentSnackBar();
    _messenger.currentState?.showSnackBar(SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      action: action == null ? null : SnackBarAction(label: action, onPressed: onAction ?? () {}),
    ));
  }

  Future<void> _handleSave(List<dynamic> args) async {
    final p = (args.isNotEmpty && args.first is Map) ? (args.first as Map) : {};
    try {
      final saved = (p['data'] as String? ?? '').isNotEmpty
          ? await FileSaver.save(base64Decode(p['data'] as String), (p['name'] ?? '') as String, p['mime'] as String?)
          : await FileSaver.saveUrl((p['url'] ?? '') as String, (p['name'] ?? '') as String);
      _toast(
        'Saved to ${saved.where}',
        action: Ck.isMobile ? 'Share' : null,
        onAction: () => FileSaver.shareFile(saved.path),
      );
      if (Ck.isMobile && saved.where == 'Files') {
        await FileSaver.shareFile(saved.path);
      }
    } catch (e) {
      _toast("Couldn't save the file. Check the app's photo permission and try again.");
    }
  }

  Future<NavigationActionPolicy> _route(NavigationAction action, {required bool popup}) async {
    final uri = action.request.url;
    if (uri == null) return NavigationActionPolicy.ALLOW;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'about' || scheme == 'blob' || scheme == 'data' || scheme == 'javascript') {
      return NavigationActionPolicy.ALLOW;
    }
    // mailto:, tel:, whatsapp:, app links and other websites open outside.
    if (scheme != 'http' && scheme != 'https') {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return NavigationActionPolicy.CANCEL;
    }
    if (popup || Ck.isInAppHost(uri)) return NavigationActionPolicy.ALLOW;
    if (action.isForMainFrame) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return NavigationActionPolicy.CANCEL;
    }
    return NavigationActionPolicy.ALLOW;
  }

  /// window.open: account-connect and sign-in pages open in an in-app popup
  /// that shares this window's session, so their callback reaches the web
  /// app. Any other site opens in the browser.
  Future<bool> _openWindow(CreateWindowAction action) async {
    final url = action.request.url;
    if (url != null && url.toString().isNotEmpty && !Ck.isInAppHost(url) && url.scheme.startsWith('http')) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
      return false;
    }
    if (!mounted) return false;
    await Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _PopupWindow(action: action, settings: _settings, route: _route),
    ));
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return ScaffoldMessenger(
      key: _messenger,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          if (await _web?.canGoBack() ?? false) {
            await _web?.goBack();
          } else {
            await SystemNavigator.pop();
          }
        },
        child: Scaffold(
          backgroundColor: Colors.white,
          body: SafeArea(
            bottom: false,
            child: Stack(children: [
              InAppWebView(
                initialUrlRequest: URLRequest(url: WebUri(Ck.appUrl)),
                initialSettings: _settings,
                pullToRefreshController: _refresh,
                initialUserScripts: UnmodifiableListView([
                  UserScript(
                    source: _bridgeJs.replaceAll('__PLATFORM__', Ck.platform),
                    injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                  ),
                ]),
                onWebViewCreated: (c) {
                  _web = c;
                  c.addJavaScriptHandler(
                    handlerName: 'ckAuth',
                    callback: (args) {
                      final p = (args.isNotEmpty && args.first is Map) ? args.first as Map : {};
                      Session.set(p['token'] as String?);
                      return null;
                    },
                  );
                  c.addJavaScriptHandler(handlerName: 'ckSave', callback: (args) => _handleSave(args));
                  c.addJavaScriptHandler(
                    handlerName: 'ckShare',
                    callback: (args) async {
                      final p = (args.isNotEmpty && args.first is Map) ? args.first as Map : {};
                      await FileSaver.shareText(
                          title: p['title'] as String?, text: p['text'] as String?, url: p['url'] as String?);
                      return true;
                    },
                  );
                },
                shouldOverrideUrlLoading: (c, action) => _route(action, popup: false),
                onCreateWindow: (c, action) => _openWindow(action),
                onDownloadStartRequest: (c, req) async {
                  await _handleSave([
                    {'url': req.url.toString(), 'name': req.suggestedFilename ?? ''}
                  ]);
                },
                onPermissionRequest: (c, req) async => PermissionResponse(
                  resources: req.resources,
                  action: PermissionResponseAction.GRANT,
                ),
                onProgressChanged: (c, p) {
                  if (p == 100) _refresh?.endRefreshing();
                  setState(() => _progress = p / 100);
                },
                onLoadStop: (c, url) {
                  _refresh?.endRefreshing();
                  if (_offline) setState(() => _offline = false);
                },
                onReceivedError: (c, req, err) {
                  _refresh?.endRefreshing();
                  if (req.isForMainFrame ?? false) {
                    final type = err.type;
                    if (type == WebResourceErrorType.HOST_LOOKUP ||
                        type == WebResourceErrorType.NOT_CONNECTED_TO_INTERNET ||
                        type == WebResourceErrorType.TIMEOUT ||
                        type == WebResourceErrorType.CANNOT_CONNECT_TO_HOST) {
                      setState(() => _offline = true);
                    }
                  }
                },
              ),
              if (_progress < 1)
                LinearProgressIndicator(value: _progress, minHeight: 2, color: _brand, backgroundColor: Colors.transparent),
              if (_offline) _OfflineView(onRetry: () {
                setState(() => _offline = false);
                _web?.reload();
              }),
            ]),
          ),
        ),
      ),
    );
  }
}

class _PopupWindow extends StatelessWidget {
  const _PopupWindow({required this.action, required this.settings, required this.route});

  final CreateWindowAction action;
  final InAppWebViewSettings settings;
  final Future<NavigationActionPolicy> Function(NavigationAction, {required bool popup}) route;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: const Color(0xFF111827),
        elevation: 0.5,
        title: const Text('Connect account', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).pop()),
      ),
      body: InAppWebView(
        windowId: action.windowId,
        initialSettings: settings,
        shouldOverrideUrlLoading: (c, a) => route(a, popup: true),
        onCloseWindow: (c) {
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
        },
      ),
    );
  }
}

class _OfflineView extends StatelessWidget {
  const _OfflineView({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Container(
        color: Colors.white,
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(Icons.wifi_off_rounded, size: 48, color: Color(0xFF9CA3AF)),
          const SizedBox(height: 16),
          const Text("You're offline", style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Color(0xFF111827))),
          const SizedBox(height: 8),
          const Text('Creativeklux needs the internet. Check your connection, then try again.',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 14, color: Color(0xFF6B7280))),
          const SizedBox(height: 24),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _brand, padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14)),
            onPressed: onRetry,
            child: const Text('Try again'),
          ),
        ]),
      ),
    );
  }
}
