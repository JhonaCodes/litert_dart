// Bindings for the small stream proxy library (src/litert_dart_stream_proxy.c),
// resolved from the `package:litert_dart/stream_proxy` code asset added by
// hook/build.dart. Written by hand: the library has five functions.
@DefaultAsset('package:litert_dart/stream_proxy')
library;

import 'dart:ffi';

/// Version of the proxy ABI these bindings expect.
const int streamProxyAbiVersion = 1;

/// Dart side of the proxy: receives heap copies of the chunk text and error
/// (either may be `nullptr`), to be freed with [streamProxyFreeString].
typedef StreamProxyChunkCallback = Void Function(
  Pointer<Void> userData,
  Pointer<Char> text,
  Uint8 isFinal,
  Pointer<Char> error,
);

typedef _GetTextNative = UnsignedInt Function(
  Pointer<Void> chunk,
  Pointer<Pointer<Char>> out,
);
typedef _IsFinalNative = UnsignedInt Function(
  Pointer<Void> chunk,
  Pointer<Bool> out,
);

@Native<Int32 Function()>(symbol: 'litert_dart_stream_proxy_version')
external int streamProxyVersion();

@Native<
  Pointer<Void> Function(
    Pointer<NativeFunction<StreamProxyChunkCallback>>,
    Pointer<Void>,
    Pointer<NativeFunction<_GetTextNative>>,
    Pointer<NativeFunction<_IsFinalNative>>,
    Pointer<NativeFunction<_GetTextNative>>,
  )
>(symbol: 'litert_dart_stream_proxy_create')
external Pointer<Void> _streamProxyCreate(
  Pointer<NativeFunction<StreamProxyChunkCallback>> dartCallback,
  Pointer<Void> userData,
  Pointer<NativeFunction<_GetTextNative>> getText,
  Pointer<NativeFunction<_IsFinalNative>> isFinal,
  Pointer<NativeFunction<_GetTextNative>> getError,
);

/// Creates a proxy that forwards each LiteRT-LM stream chunk to
/// [dartCallback], using the given chunk accessors of the LiteRT-LM library.
Pointer<Void> streamProxyCreate(
  Pointer<NativeFunction<StreamProxyChunkCallback>> dartCallback, {
  required Pointer<NativeFunction> getText,
  required Pointer<NativeFunction> isFinal,
  required Pointer<NativeFunction> getError,
}) => _streamProxyCreate(
  dartCallback,
  nullptr,
  getText.cast(),
  isFinal.cast(),
  getError.cast(),
);

/// The `LiteRtLmStreamCallback` to pass together with a proxy as its
/// callback data.
@Native<Void Function(Pointer<Void>, Pointer<Void>)>(
  symbol: 'litert_dart_stream_proxy_callback',
)
external void streamProxyCallback(Pointer<Void> proxy, Pointer<Void> chunk);

@Native<Void Function(Pointer<Void>)>(
  symbol: 'litert_dart_stream_proxy_destroy',
)
external void streamProxyDestroy(Pointer<Void> proxy);

@Native<Void Function(Pointer<Char>)>(
  symbol: 'litert_dart_stream_proxy_free_string',
)
external void streamProxyFreeString(Pointer<Char> str);
