import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

@JS('createMeetingModel')
external _Session _create(JSFunction notify);

extension type _Session(JSObject _) implements JSObject {
  external void supply(String name, bool asset, JSUint8Array data);
  external JSPromise<JSString> request(String message);
  external void feed(JSUint8Array data);
  external void dispose();
}

class ModelHost {
  _Session? _session;

  Future<void> init(String script, void Function(String) onEvent) async {
    // Only the application bundle provides JavaScript. Never inject model bytes as code.
    final element = web.HTMLScriptElement()..textContent = script;
    web.document.head!.appendChild(element);
    element.remove();
    _session = _create(((JSString value) => onEvent(value.toDart)).toJS);
  }

  Future<void> supply(String name, bool asset, Uint8List data) async {
    _session!.supply(name, asset, data.toJS);
  }

  Future<String> request(String message) async =>
      (await _session!.request(message).toDart).toDart;
  Future<void> feed(Uint8List data) async => _session!.feed(data.toJS);
  Future<void> dispose() async {
    _session?.dispose();
    _session = null;
  }
}
