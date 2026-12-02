import 'dart:convert';

/// Name used to tag every console line emitted by [kNetworkLoggingScript], so
/// the host can tell Chatwoot's own console output apart from ours.
const String kNetworkLogPrefix = 'SHUTTLERS_NET:';

/// A single network call observed inside the Chatwoot webview.
///
/// Produced by [ChatwootNetworkEvent.tryParse] from a console line emitted by
/// [kNetworkLoggingScript]. [status] and [durationMs] are null while the call
/// is still in flight (`phase == 'start'`) and populated on completion.
///
/// A `phase == 'message'` event is a server push received on a websocket. Only
/// pushes the script knows how to summarise are reported, and only as
/// [messageEvent], [conversationStatus] and [conversationId] — never the body.
class ChatwootNetworkEvent {
  const ChatwootNetworkEvent({
    required this.phase,
    required this.kind,
    required this.method,
    required this.url,
    this.status,
    this.durationMs,
    this.error,
    this.messageEvent,
    this.conversationStatus,
    this.conversationId,
  });

  /// 'start', 'end', 'error', or 'message' for a websocket push.
  final String phase;

  /// 'fetch', 'xhr' or 'websocket'.
  final String kind;

  final String method;
  final String url;

  /// HTTP status, or the close code for a websocket. Null while in flight.
  final int? status;

  /// Wall-clock duration in milliseconds. Null while in flight.
  final int? durationMs;

  /// Failure message, when [phase] is 'error'.
  final String? error;

  /// Chatwoot's event name for a websocket push, e.g.
  /// `conversation.status_changed`. Only set when [phase] is 'message'.
  final String? messageEvent;

  /// The conversation's new status ('open', 'resolved', 'pending', …) carried
  /// by a `conversation.status_changed` push.
  final String? conversationStatus;

  /// The conversation's id carried by a `conversation.status_changed` push.
  final int? conversationId;

  /// Parses a console line produced by [kNetworkLoggingScript].
  ///
  /// Returns null for any line that is not one of ours or that does not parse —
  /// Chatwoot's own console output flows through the same callback, and a
  /// truncated line (iOS caps each console argument at 3000 characters) must
  /// not throw inside the console handler.
  static ChatwootNetworkEvent? tryParse(String message) {
    final start = message.indexOf(kNetworkLogPrefix);
    if (start == -1) return null;
    final payload = message.substring(start + kNetworkLogPrefix.length).trim();
    try {
      final decoded = jsonDecode(payload);
      if (decoded is! Map<String, dynamic>) return null;
      final phase = decoded['phase'];
      final kind = decoded['kind'];
      final url = decoded['url'];
      if (phase is! String || kind is! String || url is! String) return null;
      return ChatwootNetworkEvent(
        phase: phase,
        kind: kind,
        method: decoded['method'] is String ? decoded['method'] as String : 'GET',
        url: url,
        status: decoded['status'] is int ? decoded['status'] as int : null,
        durationMs: decoded['durationMs'] is int ? decoded['durationMs'] as int : null,
        error: decoded['error'] is String ? decoded['error'] as String : null,
        messageEvent: decoded['messageEvent'] is String ? decoded['messageEvent'] as String : null,
        conversationStatus: decoded['conversationStatus'] is String ? decoded['conversationStatus'] as String : null,
        conversationId: decoded['conversationId'] is int ? decoded['conversationId'] as int : null,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  String toString() {
    final buffer = StringBuffer('[$kind] $method $url');
    if (status != null) buffer.write(' -> $status');
    if (durationMs != null) buffer.write(' (${durationMs}ms)');
    if (error != null) buffer.write(' error: $error');
    if (messageEvent != null) buffer.write(' <- $messageEvent');
    if (conversationStatus != null) buffer.write(' status=$conversationStatus');
    return buffer.toString();
  }
}

/// JavaScript that wraps `fetch`, `XMLHttpRequest` and `WebSocket` and reports
/// each call as a single `console.log` line prefixed with [kNetworkLogPrefix].
///
/// Reported over the console rather than a dedicated JavaScript channel so the
/// host needs no extra channel registration, and so a malformed payload can
/// never reach the `ReactNativeWebView` channel Chatwoot's own events use.
///
/// Deliberate constraints:
///  * One short line per call. iOS truncates each console argument at 3000
///    characters, so URLs are capped and bodies are never logged.
///  * Websocket pushes are reported only for an allowlisted Chatwoot event
///    (`conversation.status_changed`) and only as its name, status and id. The
///    raw frame is checked with a cheap substring test first, so the frequent
///    ActionCable pings are never JSON-parsed.
///  * Pushes are observed by hooking `WebSocket.prototype.send`, not only the
///    constructor: ActionCable captures `window.WebSocket` when its bundle
///    loads, which can be before this script runs, so a constructor wrap alone
///    could miss its socket. Every ActionCable socket sends its subscribe
///    command before any push arrives, so hooking the first send loses nothing.
///  * Guarded by a global flag — the script is injected on every page load and
///    must not wrap an already-wrapped function.
///  * Every hook is wrapped in try/catch: a throw here would break Chatwoot's
///    own networking, not just the logging.
const String kNetworkLoggingScript = r'''
(function () {
  if (window.__shuttlersNetLogged) { return; }
  window.__shuttlersNetLogged = true;

  var PREFIX = 'SHUTTLERS_NET:';
  var MAX_URL = 300;

  function clip(value) {
    var text = String(value == null ? '' : value);
    return text.length > MAX_URL ? text.slice(0, MAX_URL) + '…' : text;
  }

  function report(data) {
    try { console.log(PREFIX + JSON.stringify(data)); } catch (e) {}
  }

  var nativeFetch = window.fetch;
  if (typeof nativeFetch === 'function') {
    window.fetch = function (input, init) {
      var url, method;
      try {
        url = clip(typeof input === 'string' ? input : (input && input.url));
        method = (init && init.method) || (input && input.method) || 'GET';
      } catch (e) { url = ''; method = 'GET'; }
      var startedAt = Date.now();
      report({ phase: 'start', kind: 'fetch', method: method, url: url });
      return nativeFetch.apply(this, arguments).then(function (response) {
        report({
          phase: 'end', kind: 'fetch', method: method, url: url,
          status: response && response.status, durationMs: Date.now() - startedAt
        });
        return response;
      }, function (error) {
        report({
          phase: 'error', kind: 'fetch', method: method, url: url,
          durationMs: Date.now() - startedAt, error: clip(error && error.message)
        });
        throw error;
      });
    };
  }

  var NativeXhr = window.XMLHttpRequest;
  if (typeof NativeXhr === 'function' && NativeXhr.prototype) {
    var nativeOpen = NativeXhr.prototype.open;
    var nativeSend = NativeXhr.prototype.send;
    NativeXhr.prototype.open = function (method, url) {
      try { this.__shuttlersMethod = method; this.__shuttlersUrl = clip(url); } catch (e) {}
      return nativeOpen.apply(this, arguments);
    };
    NativeXhr.prototype.send = function () {
      var self = this;
      var method = self.__shuttlersMethod || 'GET';
      var url = self.__shuttlersUrl || '';
      var startedAt = Date.now();
      try {
        report({ phase: 'start', kind: 'xhr', method: method, url: url });
        self.addEventListener('loadend', function () {
          report({
            phase: 'end', kind: 'xhr', method: method, url: url,
            status: self.status, durationMs: Date.now() - startedAt
          });
        });
      } catch (e) {}
      return nativeSend.apply(this, arguments);
    };
  }

  var NativeWebSocket = window.WebSocket;

  var WATCHED_PUSH = 'conversation.status_changed';

  function inspectPush(url, data) {
    try {
      if (typeof data !== 'string' || data.indexOf(WATCHED_PUSH) === -1) { return; }
      var frame = JSON.parse(data);
      var message = frame && frame.message;
      if (!message || message.event !== WATCHED_PUSH) { return; }
      var payload = message.data || {};
      report({
        phase: 'message', kind: 'websocket', method: 'WS', url: clip(url),
        messageEvent: WATCHED_PUSH,
        conversationStatus: typeof payload.status === 'string' ? payload.status : null,
        conversationId: typeof payload.id === 'number' ? payload.id : null
      });
    } catch (e) {}
  }

  function watchPushes(socket) {
    try {
      if (!socket || socket.__shuttlersPushWatched) { return; }
      socket.__shuttlersPushWatched = true;
      socket.addEventListener('message', function (event) {
        inspectPush(socket.url, event && event.data);
      });
    } catch (e) {}
  }

  if (typeof NativeWebSocket === 'function' && NativeWebSocket.prototype) {
    var nativeSocketSend = NativeWebSocket.prototype.send;
    if (typeof nativeSocketSend === 'function') {
      NativeWebSocket.prototype.send = function () {
        watchPushes(this);
        return nativeSocketSend.apply(this, arguments);
      };
    }
  }

  if (typeof NativeWebSocket === 'function') {
    var WrappedWebSocket = function (url, protocols) {
      var socket = protocols === undefined
        ? new NativeWebSocket(url)
        : new NativeWebSocket(url, protocols);
      var startedAt = Date.now();
      report({ phase: 'start', kind: 'websocket', method: 'WS', url: clip(url) });
      watchPushes(socket);
      try {
        socket.addEventListener('close', function (event) {
          report({
            phase: 'end', kind: 'websocket', method: 'WS', url: clip(url),
            status: event && event.code, durationMs: Date.now() - startedAt
          });
        });
        socket.addEventListener('error', function () {
          report({
            phase: 'error', kind: 'websocket', method: 'WS', url: clip(url),
            durationMs: Date.now() - startedAt, error: 'socket error'
          });
        });
      } catch (e) {}
      return socket;
    };
    WrappedWebSocket.prototype = NativeWebSocket.prototype;
    try {
      WrappedWebSocket.CONNECTING = NativeWebSocket.CONNECTING;
      WrappedWebSocket.OPEN = NativeWebSocket.OPEN;
      WrappedWebSocket.CLOSING = NativeWebSocket.CLOSING;
      WrappedWebSocket.CLOSED = NativeWebSocket.CLOSED;
    } catch (e) {}
    window.WebSocket = WrappedWebSocket;
  }
})();
''';
