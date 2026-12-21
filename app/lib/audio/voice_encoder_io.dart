import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'wav.dart';

class VoiceBackend {
  VoiceBackend._(this._commands, this._replies);

  final SendPort _commands;
  final StreamIterator<dynamic> _replies;

  /// A test runner can supply the package library directory because it does
  /// not link native plugins in the same way a Flutter app does.
  static Future<VoiceBackend> open(String asset, {String? libraryPath}) async {
    final model = await rootBundle.load(asset);
    final incoming = ReceivePort();
    final replies = StreamIterator<dynamic>(incoming);
    try {
      await Isolate.spawn(
        _run,
        (incoming.sendPort, TransferableTypedData.fromList([model]), libraryPath),
        onExit: incoming.sendPort,
        onError: incoming.sendPort,
      );
      final port = await _receive(replies);
      if (port is! SendPort) throw StateError('Could not load speaker model: $port');
      return VoiceBackend._(port, replies);
    } catch (_) {
      incoming.close();
      rethrow;
    }
  }

  static Future<Object> _receive(StreamIterator<dynamic> replies) async {
    if (!await replies.moveNext() || replies.current == null) {
      throw StateError('Speaker encoder exited');
    }
    return replies.current as Object;
  }

  Future<Float32List> encode(Uint8List pcm) async {
    _commands.send(pcm);
    final reply = await _receive(_replies);
    if (reply is! Float32List) throw StateError('Speaker inference failed: $reply');
    return reply;
  }

  void dispose() {
    _commands.send(null);
    unawaited(_replies.cancel());
  }
}

Future<void> _run((SendPort, TransferableTypedData, String?) args) async {
  final (reply, asset, libraryPath) = args;
  final commands = ReceivePort();
  sherpa.SpeakerEmbeddingExtractor? model;
  try {
    sherpa.initBindings(libraryPath);
    // The native API takes a path. Only the public model touches disk.
    final temp = await Directory.systemTemp.createTemp('meeting-voice-');
    try {
      final file = File('${temp.path}/campplus.onnx');
      await file.writeAsBytes(asset.materialize().asUint8List());
      model = sherpa.SpeakerEmbeddingExtractor(
        config: sherpa.SpeakerEmbeddingExtractorConfig(model: file.path, debug: false),
      );
    } finally {
      await temp.delete(recursive: true);
    }

    reply.send(commands.sendPort);
    await for (final data in commands) {
      if (data == null) break;
      final pcm = ByteData.sublistView(data as Uint8List);
      final samples = Float32List(pcm.lengthInBytes ~/ 2);
      for (var i = 0; i < samples.length; i++) {
        samples[i] = pcm.getInt16(i * 2, Endian.little) / 32768;
      }
      final stream = model.createStream();
      try {
        stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
        stream.inputFinished();
        if (!model.isReady(stream)) throw StateError('Insufficient speech');
        reply.send(model.compute(stream));
      } finally {
        stream.free();
      }
    }
  } catch (error) {
    reply.send(error.toString());
  } finally {
    commands.close();
    model?.free();
  }
}
