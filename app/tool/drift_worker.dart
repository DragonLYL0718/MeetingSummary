// Web worker for the shared Drift database. Migrations run in AppDatabase
// on first open, including when an existing browser library is upgraded.
// Rebuild with: dart compile js -O4 tool/drift_worker.dart -o web/drift_worker.js
import 'package:drift/wasm.dart';

void main() => WasmDatabase.workerMainForOpen();
