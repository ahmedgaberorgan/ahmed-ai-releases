"""تركيب الدبلجة: عينة صوت لكل متكلم، توليد الجمل، وخلطها مع الموسيقى الأصلية."""
import subprocess
import soundfile as sf

MAX_SPEED = 1.35


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-v", "error", "-y", *map(str, args)], check=True)


def seconds(path):
    return sf.info(str(path)).duration


def references(vocals, lines, work, limit=15.0):
    """أطول جمل كل متكلم من الصوت المفصول (لحد 15 ثانية) ومعاها نصها الأصلي."""
    refs = {}
    for who in sorted({l["speaker"] for l in lines}):
        mine = sorted((l for l in lines if l["speaker"] == who), key=lambda l: l["start"] - l["end"])
        picked, total = [], 0.0
        for l in mine:
            d = l["end"] - l["start"]
            if picked and total + d > limit:
                continue
            picked.append(l)
            total += min(d, limit)
        picked.sort(key=lambda l: l["start"])
        parts = "".join(
            f"[0:a]atrim={l['start']:.3f}:{min(l['end'], l['start'] + limit):.3f},asetpts=PTS-STARTPTS[p{i}];"
            for i, l in enumerate(picked))
        joined = "".join(f"[p{i}]" for i in range(len(picked)))
        out = work / f"ref{who}.wav"
        ffmpeg("-i", vocals, "-filter_complex", f"{parts}{joined}concat=n={len(picked)}:v=0:a=1[a]",
               "-map", "[a]", "-ac", "1", "-ar", "16000", out)
        refs[who] = (out, " ".join(l["original"] for l in picked).strip())
    return refs


def render(lines, vocals, background, speak, work):
    """speak(text, ref_wav, ref_text, out_wav). بيرجع ملف الصوت النهائي."""
    total = seconds(background)
    lines = sorted(lines, key=lambda l: l["start"])
    refs = references(vocals, lines, work)
    inputs, filters, free = [], [], 0.0
    for i, line in enumerate(lines):
        wav = work / f"line{i}.wav"
        speak(line["text"], *refs[line["speaker"]], wav)
        at = max(line["start"], free)
        until = lines[i + 1]["start"] if i + 1 < len(lines) else total
        room = until - at
        speed = MAX_SPEED if room <= 0 else min(MAX_SPEED, max(1.0, seconds(wav) / room))
        free = at + seconds(wav) / speed
        inputs += ["-i", wav]
        filters.append(f"[{i + 1}:a]aresample=48000,aformat=channel_layouts=stereo,"
                       f"atempo={speed:.3f},adelay={int(at * 1000)}:all=1[c{i}]")
    labels = "".join(f"[c{i}]" for i in range(len(lines)))
    graph = ";".join(["[0:a]aresample=48000,aformat=channel_layouts=stereo[bg]", *filters,
                      f"[bg]{labels}amix=inputs={len(lines) + 1}:duration=first:normalize=0,alimiter=limit=0.95[a]"])
    out = work / "dubbed.m4a"
    ffmpeg("-i", background, *inputs, "-filter_complex", graph, "-map", "[a]", "-c:a", "aac", "-b:a", "192k", out)
    return out
