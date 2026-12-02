import "dart:convert";

import "package:chatwoot_flutter_sdk/data/local/entity/chatwoot_user.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";

import "constants.dart";

bool isJsonString(string) {
  try {
    jsonDecode(string);
  } catch (e) {
    return false;
  }
  return true;
}

String createWootPostMessage(object) {
  final stringfyObject = "${WOOT_PREFIX}${jsonEncode(object)}";
  final script = 'window.postMessage(\'${stringfyObject}\');';
  return script;
}

String getMessage(String data) {
  return data.replaceAll(WOOT_PREFIX, '');
}

String generateScripts({ChatwootUser? user, String? locale, dynamic customAttributes}) {
  String script = '';
  if (user != null) {
    final userObject = {
      "event": PostMessageEvents.SET_USER,
      "identifier": user.identifier,
      "user": user,
    };
    script += createWootPostMessage(userObject);
  }
  if (locale != null) {
    final localeObject = {"event": PostMessageEvents.SET_LOCALE, "locale": locale};
    script += createWootPostMessage(localeObject);
  }
  if (customAttributes != null) {
    final attributeObject = {
      "event": PostMessageEvents.SET_CUSTOM_ATTRIBUTES,
      "customAttributes": customAttributes,
    };
    script += createWootPostMessage(attributeObject);
  }
  return script;
}

// Kept although deprecated: the stored conversation token (`cwCookie`) was
// written with these options, and flutter_secure_storage 10 migrates it on
// first read. Drop it with flutter_secure_storage 11, which removes it.
const _androidOptions = AndroidOptions(
  // ignore: deprecated_member_use
  encryptedSharedPreferences: true,
);
final secureStorage = new FlutterSecureStorage(aOptions: _androidOptions);
const cookieKey = 'cwCookie';

class StoreHelper {
  static Future<String> getCookie() async {
    final cookie = await secureStorage.read(key: cookieKey);
    return cookie ?? "";
  }

  static storeCookie(value) async {
    await secureStorage.write(key: cookieKey, value: value);
  }

  /// Shuttlers patch: deletes the stored conversation token.
  ///
  /// Without this the token outlives a sign-out, and the next person on the
  /// phone opens the previous person's conversation (the widget URL carries
  /// it as `cw_conversation`). Called from `ShuttlersChatwoot.signOut()` in
  /// `packages/chatwoot`. It goes through [secureStorage] rather than a fresh
  /// `FlutterSecureStorage`, because the Android options it was written with
  /// decide where the value lives.
  static Future<void> clearCookie() async {
    await secureStorage.delete(key: cookieKey);
  }
}
