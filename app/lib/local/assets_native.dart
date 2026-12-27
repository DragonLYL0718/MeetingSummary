import 'package:flutter/services.dart';

Future<Uint8List> loadAsset(String path) async =>
    Uint8List.sublistView(await rootBundle.load('assets/local/$path'));
