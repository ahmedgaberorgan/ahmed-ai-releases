import 'dart:math';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';

/// نغمة قبل الكلام: الودن بتفهمها أسرع من الجملة
enum Tone { drop, obstacle, step, unsure, car }

const _device = MethodChannel('device');
const _rate = 22050;

/// أجزاء النغمة: (من تردد، لتردد، ثانية). تردد صفر يعني سكوت
const _shapes = {
  Tone.drop: [(1000.0, 280.0, 0.40)], // هابطة
  Tone.obstacle: [(1600.0, 1600.0, 0.05), (0.0, 0.0, 0.08), (1600.0, 1600.0, 0.05)], // تكتين
  Tone.step: [(500.0, 500.0, 0.12), (0.0, 0.0, 0.06), (750.0, 750.0, 0.12)], // درجتين
  Tone.unsure: [(440.0, 440.0, 0.15)],
  Tone.car: [(900.0, 900.0, 0.10), (0.0, 0.0, 0.05), (900.0, 900.0, 0.10), (0.0, 0.0, 0.05), (900.0, 900.0, 0.10)],
};

/// توليد WAV مرة واحدة وتخزينه في الذاكرة لتقليل زمن الاستجابة وقت الخطر
final _wavCache = <Tone, Uint8List>{};

Uint8List toneWav(Tone tone) => _wavCache.putIfAbsent(tone, () => _wav(_shapes[tone]!));

Uint8List _wav(List<(double, double, double)> parts) {
  final samples = <int>[];
  var phase = 0.0;
  for (final (from, to, seconds) in parts) {
    final n = (seconds * _rate).round();
    for (var i = 0; i < n; i++) {
      final f = from + (to - from) * i / n;
      phase += 2 * pi * f / _rate;
      final fade = min(1.0, min(i, n - i) / 200); // من غير طقطقة
      samples.add(f == 0 ? 0 : (sin(phase) * fade * 26000).round());
    }
  }
  final data = ByteData(44 + samples.length * 2);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  data.setUint32(4, 36 + samples.length * 2, Endian.little);
  text(8, 'WAVEfmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, _rate, Endian.little);
  data.setUint32(28, _rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, samples.length * 2, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    data.setInt16(44 + i * 2, samples[i], Endian.little);
  }
  return data.buffer.asUint8List();
}

class Tones {
  final _player = AudioPlayer();
  bool _closed = false;
  int _seq = 0;
  late final Future<void> _ready = _player
      .setAudioContext(AudioContext(
          android: const AudioContextAndroid(
              usageType: AndroidUsageType.assistanceSonification,
              contentType: AndroidContentType.sonification,
              audioFocus: AndroidAudioFocus.none))) // ما توقفش صوت تاني
      .catchError((_) {});

  /// عربية جاية: هزة متكررة. حفرة: هزتين طوال. الباقي هزة واحدة. بيرجع بعد ما النغمة تخلص
  Future<void> play(Tone tone) async {
    if (_closed) return;
    final mine = ++_seq;
    final buzz = switch (tone) {
      Tone.car => [0, 250, 120, 250, 120, 250, 120, 250],
      Tone.drop => [0, 280, 100, 280],
      _ => [0, 180],
    };
    _device.invokeMethod('vibrate', {'pattern': buzz}).catchError((_) => HapticFeedback.vibrate());
    try {
      await _ready;
      if (_closed || mine != _seq) return;
      await _player.stop();
      if (_closed || mine != _seq) return;
      // بنستنى حدث "خلص الصوت" نفسه، مش مدة محسوبة: الصوت بيبدأ متأخر شوية على الأجهزة
      final done = _player.onPlayerComplete.first.catchError((_) {});
      await _player.play(BytesSource(toneWav(tone), mimeType: 'audio/wav'));
      final seconds = _shapes[tone]!.fold(0.0, (sum, p) => sum + p.$3);
      // لو الحدث ما جاش، بنفك الحجز بعد المدة المحسوبة + هامش
      await done.timeout(Duration(milliseconds: (seconds * 1000).round() + 800), onTimeout: () {});
    } catch (_) {
      // من غير نغمة، الكلام لسه جاي
    }
  }

  Future<void> close() async {
    _closed = true;
    await _player.dispose().catchError((_) {});
  }
}
