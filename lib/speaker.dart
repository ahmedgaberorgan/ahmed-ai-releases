import 'package:flutter_tts/flutter_tts.dart';
import 'tones.dart';

/// الكلام: نغمة الأول وبعدين الجملة. عربي مصري إن أمكن، وإلا عربي عام.
/// أي جملة جديدة بتقاطع القديمة عشان الرد يبقى فوري وما يتراكمش كلام قديم.
class Speaker {
  Speaker() {
    _init = _setup();
  }

  final _tts = FlutterTts();
  final _tones = Tones();
  late final Future<void> _init;
  bool arabic = true;
  bool _closed = false;
  int _seq = 0;

  Future<void> _setup() async {
    try {
      final hasEg = await _tts.isLanguageAvailable('ar-EG') == true;
      final hasAr = hasEg || await _tts.isLanguageAvailable('ar') == true;
      arabic = hasAr;
      await _tts.setLanguage(hasEg ? 'ar-EG' : 'ar');
      await _tts.setSpeechRate(0.55);
      await _tts.setPitch(1.0);
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {}
  }

  /// نغمة قبل الكلام، والكلام بعدها. لو وصل طلب أحدث أثناء النغمة، القديم ما يتقالش.
  Future<void> say(String text, {Tone? tone}) async {
    if (_closed) return;
    final mine = ++_seq;
    await _init;
    if (_closed || mine != _seq) return;
    try {
      await _tts.stop();
    } catch (_) {}
    if (tone != null && !_closed && mine == _seq) {
      await _tones.play(tone);
    }
    if (_closed || mine != _seq) return;
    try {
      await _tts.speak(text);
    } catch (_) {}
  }

  /// تنبيه بالصوت من غير كلام (لما الكلام نفسه مش متاح)
  Future<void> beep(Tone tone) => _closed ? Future.value() : _tones.play(tone);

  Future<void> stop() async {
    _seq++;
    try {
      await _tts.stop();
    } catch (_) {}
  }

  Future<void> close() async {
    _closed = true;
    await stop();
    await _tones.close();
  }
}
