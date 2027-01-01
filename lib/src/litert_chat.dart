import 'package:mutex/mutex.dart';

import 'client/litert_lm_client.dart';
import 'client/shims.dart';

/// A conversation that keeps its context between messages, opened with
/// `LiteRtModel.startChat`.
///
/// Unlike `LiteRtModel.ask`, which starts from zero on every call, the engine
/// keeps what was already said, so only the new message has to be read.
class LiteRtChat {
  /// Created by `LiteRtModel.startChat`.
  LiteRtChat.internal(this._handle, this._lock);

  final ConversationHandle _handle;
  final Mutex _lock;
  bool _closed = false;

  /// Whether [close] has been called.
  bool get isClosed => _closed;

  /// Sends [message] and emits the reply as it is generated.
  ///
  /// Cancelling the subscription stops the generation.
  Stream<String> send(String message, {bool think = false}) async* {
    if (_closed) throw StateError('LiteRtChat has already been closed.');
    await _lock.acquire();
    try {
      if (_closed) throw StateError('LiteRtChat has already been closed.');
      yield* _handle.chat(message, enableThinking: think);
    } finally {
      _lock.release();
    }
  }

  /// Stops the reply in progress, if any. The stream of [send] then ends
  /// normally with what was generated so far.
  void stop() {
    if (!_closed) _handle.cancelGeneration();
  }

  /// Token counts and speed of this conversation, as measured by the engine.
  SessionMetrics get metrics =>
      _closed ? SessionMetrics() : _handle.getSessionMetrics();

  /// Stops any reply in progress and frees the conversation.
  Future<void> close() async {
    if (_closed) return;
    _handle.cancelGeneration();
    _closed = true;
    await _lock.protect(() async => _handle.close());
  }
}
