/// Makes every `http` call in the app share connections (mobile and desktop).
/// On the web the browser already does this.
library;

export 'shared_http_web.dart' if (dart.library.io) 'shared_http_io.dart';
