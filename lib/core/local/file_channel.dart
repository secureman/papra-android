import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Implemented natively: streaming file pick/copy and the foreground service.
const filesChannel = MethodChannel('papra/files');

/// How far the native side is through copying a file; null when it isn't.
/// The fraction is negative when the size isn't known.
final copyProgress = ValueNotifier<double?>(null);

void initFileChannel() {
  filesChannel.setMethodCallHandler((call) async {
    if (call.method == 'copyProgress') {
      copyProgress.value = (call.arguments as num?)?.toDouble();
    }
  });
}

/// Lets the user choose a file and returns a private copy of it, or null.
Future<({String path, String name})?> pickDocument() async {
  final picked = await filesChannel.invokeMapMethod<String, String>('pickDocument');
  if (picked == null) return null;
  return (path: picked['path']!, name: picked['name']!);
}
