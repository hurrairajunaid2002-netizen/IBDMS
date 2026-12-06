/// The browser manages and reuses connections itself, so nothing to change.
R runWithSharedHttp<R>(R Function() body,
        {Duration idleTimeout = const Duration(seconds: 15)}) =>
    body();
