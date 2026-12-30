import 'dart:typed_data';

import 'package:camera/camera.dart';

/// نسخة آمنة ومجمّعة من فريم الكاميرا بصيغة NV21 (أو YUV420 محوّل لـ NV21)
/// مع حفظ `bytesPerRow` الفعلي عشان الصور ما تطلعش مموجة أو مائلة على أجهزة أندرويد.
class FrameBuffer {
  FrameBuffer({
    required this.bytes,
    required this.width,
    required this.height,
    required this.bytesPerRow,
    required this.rotation,
    this.isPackedNv21 = true,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final int bytesPerRow;
  final int rotation;

  /// هل البايتات NV21 متراصة بدون فراغات (rowStride == width) وجاهزة لـ ML Kit / Android YuvImage؟
  final bool isPackedNv21;

  /// ينسخ فريم `CameraImage` بأمان قبل ما البافر يرجع للكاميرا.
  /// يدعم كلاً من:
  /// - NV21 أحادي الطبقة (مع أو بدون padding في `bytesPerRow`)
  /// - YUV_420_888 ثلاثي الطبقات (اللي بعض أجهزة أندرويد بترجعه غصب عن `ImageFormatGroup.nv21`)
  static FrameBuffer fromCameraImage(CameraImage image, int rotation) {
    final w = image.width;
    final h = image.height;
    final normRot = ((rotation % 360) + 360) % 360;

    if (image.planes.length >= 3) {
      final nv21 = yuv420ToNv21(
        yPlane: image.planes[0].bytes,
        yRowStride: image.planes[0].bytesPerRow,
        uPlane: image.planes[1].bytes,
        uRowStride: image.planes[1].bytesPerRow,
        uPixelStride: image.planes[1].bytesPerPixel ?? 1,
        vPlane: image.planes[2].bytes,
        vRowStride: image.planes[2].bytesPerRow,
        vPixelStride: image.planes[2].bytesPerPixel ?? 1,
        width: w,
        height: h,
      );
      return FrameBuffer(
        bytes: nv21,
        width: w,
        height: h,
        bytesPerRow: w,
        rotation: normRot,
        isPackedNv21: true,
      );
    }

    final plane = image.planes.first;
    final rowStride = plane.bytesPerRow > 0 ? plane.bytesPerRow : w;
    final raw = plane.bytes;

    // لو فيه padding في الصفوف نحوله لـ NV21 متراصة عشان نتفادى أي عطب في ML Kit أو YuvImage
    if (rowStride != w && raw.length >= rowStride * h) {
      final packed = packNv21Stride(raw, w, h, rowStride);
      return FrameBuffer(
        bytes: packed,
        width: w,
        height: h,
        bytesPerRow: w,
        rotation: normRot,
        isPackedNv21: true,
      );
    }

    return FrameBuffer(
      bytes: Uint8List.fromList(raw),
      width: w,
      height: h,
      bytesPerRow: w,
      rotation: normRot,
      isPackedNv21: raw.length >= w * h + (w * (h ~/ 2)),
    );
  }
}

/// إزالة فراغات `rowStride` من NV21 لتصبح بطول `w * h * 3 ~/ 2` متراصة تماماً.
Uint8List packNv21Stride(Uint8List src, int width, int height, int rowStride) {
  final uvHeight = height ~/ 2;
  final out = Uint8List(width * height + width * uvHeight);
  // نسخ طبقة Y
  for (var y = 0; y < height; y++) {
    final srcOff = y * rowStride;
    final dstOff = y * width;
    if (srcOff + width <= src.length) {
      out.setRange(dstOff, dstOff + width, src, srcOff);
    } else if (srcOff < src.length) {
      final avail = src.length - srcOff;
      out.setRange(dstOff, dstOff + avail, src, srcOff);
    }
  }
  // نسخ طبقة VU المتبادلة
  final uvSrcBase = rowStride * height;
  final uvDstBase = width * height;
  for (var y = 0; y < uvHeight; y++) {
    final srcOff = uvSrcBase + y * rowStride;
    final dstOff = uvDstBase + y * width;
    if (srcOff + width <= src.length) {
      out.setRange(dstOff, dstOff + width, src, srcOff);
    } else if (srcOff < src.length) {
      final avail = src.length - srcOff;
      out.setRange(dstOff, dstOff + avail, src, srcOff);
    }
  }
  return out;
}

/// تحويل YUV_420_888 ثلاثي الطبقات إلى NV21 متراصة (Y ثم V,U متبادلان).
Uint8List yuv420ToNv21({
  required Uint8List yPlane,
  required int yRowStride,
  required Uint8List uPlane,
  required int uRowStride,
  required int uPixelStride,
  required Uint8List vPlane,
  required int vRowStride,
  required int vPixelStride,
  required int width,
  required int height,
}) {
  final uvHeight = height ~/ 2;
  final uvWidth = width ~/ 2;
  final out = Uint8List(width * height + width * uvHeight);

  // Y
  for (var y = 0; y < height; y++) {
    final srcOff = y * yRowStride;
    final dstOff = y * width;
    if (srcOff + width <= yPlane.length) {
      out.setRange(dstOff, dstOff + width, yPlane, srcOff);
    } else if (srcOff < yPlane.length) {
      final avail = yPlane.length - srcOff;
      out.setRange(dstOff, dstOff + avail, yPlane, srcOff);
    }
  }

  // VU interleaved (NV21)
  var dst = width * height;
  for (var y = 0; y < uvHeight; y++) {
    for (var x = 0; x < uvWidth; x++) {
      final vIdx = y * vRowStride + x * vPixelStride;
      final uIdx = y * uRowStride + x * uPixelStride;
      out[dst++] = vIdx < vPlane.length ? vPlane[vIdx] : 128;
      out[dst++] = uIdx < uPlane.length ? uPlane[uIdx] : 128;
    }
  }
  return out;
}

/// تحويل فريم NV21 (مع احترام `bytesPerRow` والدوران) إلى صورة RGB مربعة ومعدولة.
Uint8List nv21ToSquareRgb(
  Uint8List bytes,
  int width,
  int height,
  int rotation,
  int size, {
  int? bytesPerRow,
}) {
  final out = Uint8List(size * size * 3);
  if (width <= 0 || height <= 0 || size <= 0 || bytes.isEmpty) return out;

  final stride = (bytesPerRow != null && bytesPerRow >= width) ? bytesPerRow : width;
  final uvBase = stride * height;
  final normRot = ((rotation % 360) + 360) % 360;
  final denom = size > 1 ? size - 1 : 1;
  final maxX = width - 1;
  final maxY = height - 1;
  var i = 0;

  for (var row = 0; row < size; row++) {
    final v = row / denom;
    for (var col = 0; col < size; col++) {
      final u = col / denom;
      final (fx, fy) = switch (normRot) {
        90 => (v, 1.0 - u),
        270 => (1.0 - v, u),
        180 => (1.0 - u, 1.0 - v),
        _ => (u, v),
      };
      final x = (fx * maxX).round().clamp(0, maxX);
      final y = (fy * maxY).round().clamp(0, maxY);
      final yIdx = y * stride + x;
      final luma = yIdx < bytes.length ? bytes[yIdx] : 0;
      final uvIdx = uvBase + (y >> 1) * stride + (x & ~1);
      if (uvIdx + 1 >= bytes.length) {
        out[i++] = luma;
        out[i++] = luma;
        out[i++] = luma;
        continue;
      }
      final cr = bytes[uvIdx] - 128;
      final cb = bytes[uvIdx + 1] - 128;
      out[i++] = (luma + 1.402 * cr).round().clamp(0, 255);
      out[i++] = (luma - 0.344 * cb - 0.714 * cr).round().clamp(0, 255);
      out[i++] = (luma + 1.772 * cb).round().clamp(0, 255);
    }
  }
  return out;
}

/// حساب متوسط إضاءة الصورة من طبقة Y فقط مع احترام `bytesPerRow` (عشان padding ما يظلمش النتيجة).
int lumaBrightness(Uint8List bytes, int width, int height, {int? bytesPerRow}) {
  if (width <= 0 || height <= 0 || bytes.isEmpty) return 0;
  final stride = (bytesPerRow != null && bytesPerRow >= width) ? bytesPerRow : width;
  final stepX = width > 32 ? width ~/ 16 : 1;
  final stepY = height > 32 ? height ~/ 16 : 1;
  var sum = 0;
  var count = 0;
  for (var y = 0; y < height; y += stepY) {
    final rowOff = y * stride;
    if (rowOff >= bytes.length) break;
    for (var x = 0; x < width; x += stepX) {
      final idx = rowOff + x;
      if (idx >= bytes.length) break;
      sum += bytes[idx];
      count++;
    }
  }
  return count == 0 ? 0 : sum ~/ count;
}

/// تحويل `CameraImage` مباشرة إلى مربع RGB معدل.
Uint8List cameraImageToSquareRgb(CameraImage image, int rotation, int size) {
  final frame = FrameBuffer.fromCameraImage(image, rotation);
  return nv21ToSquareRgb(
    frame.bytes,
    frame.width,
    frame.height,
    frame.rotation,
    size,
    bytesPerRow: frame.bytesPerRow,
  );
}
