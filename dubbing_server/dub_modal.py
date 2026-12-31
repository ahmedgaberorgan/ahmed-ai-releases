"""استوديو الدبلجة الخاص: VoxCPM2 (تقليد الصوت) + Demucs (فصل الموسيقى) على Modal.

النشر:  pip install modal && modal setup
        FIREBASE_PROJECT_ID=اسم-مشروعك modal deploy dub_modal.py
"""
import os
import modal

PROJECT = os.environ.get("FIREBASE_PROJECT_ID", "")
WEEKLY_MINUTES = 2  # حد كل مستخدم في الأسبوع، غيّره من هنا
GLOBAL_WEEKLY_MINUTES = 60  # سقف لكل المستخدمين مع بعض عشان رصيدك ما يتسحبش بحسابات كتير

image = (modal.Image.debian_slim(python_version="3.11")
         .apt_install("ffmpeg")
         .pip_install("voxcpm==2.0.3", "demucs==4.1.0", "fastapi[standard]", "python-multipart",
                      "google-auth", "requests", "soundfile")
         .env({"HF_HOME": "/models/hf", "TORCH_HOME": "/models/torch", "FIREBASE_PROJECT_ID": PROJECT})
         .add_local_python_source("engine"))

app = modal.App("ai-app-dub", image=image)
models = modal.Volume.from_name("dub-models", create_if_missing=True)
usage = modal.Dict.from_name("dub-usage", create_if_missing=True)


@app.cls(gpu="T4", volumes={"/models": models}, timeout=900, scaledown_window=60, max_containers=1)
class Studio:
    @modal.enter()
    def load(self):
        from voxcpm import VoxCPM
        self.model = VoxCPM.from_pretrained("openbmb/VoxCPM2", load_denoiser=False)

    @modal.asgi_app()
    def web(self):
        import json
        import subprocess
        import sys
        import tempfile
        import time
        from pathlib import Path

        import soundfile as sf
        from fastapi import FastAPI, File, Form, Header, HTTPException, UploadFile
        from fastapi.responses import Response
        from google.auth.transport import requests as google_requests
        from google.oauth2 import id_token

        import engine

        api = FastAPI()
        project = os.environ["FIREBASE_PROJECT_ID"]

        def fail(code, message):
            raise HTTPException(code, detail={"message": message})

        def speak(text, ref, ref_text, out):
            extra = {"prompt_wav_path": str(ref), "prompt_text": ref_text} if ref_text else {}
            wav = self.model.generate(text=text, reference_wav_path=str(ref), cfg_value=2.0,
                                      inference_timesteps=10, **extra)
            sf.write(str(out), wav, self.model.tts_model.sample_rate)

        @api.post("/dub")
        def dub(audio: UploadFile = File(...), lines: str = Form(...), consent: str = Form(""),
                authorization: str = Header("")):
            import math
            # من غير مشروع محدد أي توكن من أي مشروع هيعدي، فنرفض
            if not project:
                fail(500, "السيرفر اتنشر من غير FIREBASE_PROJECT_ID")
            auth_parts = authorization.strip().split(None, 1)
            raw_token = auth_parts[1].strip() if len(auth_parts) == 2 and auth_parts[0].lower() == "bearer" else ""
            if not raw_token:
                fail(401, "سجل دخول تاني")
            try:
                user = id_token.verify_firebase_token(
                    raw_token, google_requests.Request(), audience=project)
                assert user and user.get("email_verified")
            except Exception:
                fail(401, "سجل دخول تاني")
            if consent != "yes":
                fail(400, "لازم توافق إن معاك إذن أصحاب الأصوات")
            # بالأسبوع، لأن Modal Dict بيمسح المدخلات اللي محدش لمسها 7 أيام
            key = f"{user['sub']}:{time.strftime('%G-%V')}"
            try:
                raw_items = json.loads(lines)
            except Exception:
                fail(400, "صيغة الجمل غير صالحة")
            if not isinstance(raw_items, list) or not 0 < len(raw_items) <= 150:
                fail(400, "عدد الجمل مش مناسب")

            max_upload = 30 * 1024 * 1024
            payload = audio.file.read(max_upload + 1)
            if len(payload) > max_upload:
                fail(413, "حجم ملف الصوت أكبر من 30 ميجا")

            with tempfile.TemporaryDirectory() as tmp:
                work = Path(tmp)
                source = work / "source.wav"
                (work / "upload").write_bytes(payload)
                engine.ffmpeg("-i", work / "upload", "-t", "300", "-ac", "2", "-ar", "44100", source)
                length = engine.seconds(source)
                items = []
                for l in raw_items:
                    if not isinstance(l, dict):
                        continue
                    try:
                        speaker = int(l.get("speaker", 1))
                        start = float(l["start"])
                        end = float(l["end"])
                    except Exception:
                        continue
                    if not (math.isfinite(start) and math.isfinite(end)):
                        continue
                    start = max(0.0, start)
                    end = min(length, end)
                    text = str(l.get("text", ""))[:600].strip()
                    if end - start > 0.2 and text:
                        items.append({
                            "speaker": speaker,
                            "start": start,
                            "end": end,
                            "text": text,
                            "original": str(l.get("original", ""))[:600],
                        })
                if not items:
                    fail(400, "مفيش كلام ينفع يتدبلج")
                total_key = f"all:{time.strftime('%G-%V')}"
                if usage.get(total_key, 0) + length > GLOBAL_WEEKLY_MINUTES * 60:
                    fail(429, "الاستوديو خلص حصته الأسبوع ده")
                used = usage.get(key, 0)
                if used + length > WEEKLY_MINUTES * 60 + 2:
                    left = int(max(0, WEEKLY_MINUTES * 60 - used))
                    fail(400, f"فاضل لك {left} ثانية الأسبوع ده، والفيديو {int(length)} ثانية")
                subprocess.run([sys.executable, "-m", "demucs", "--two-stems=vocals", "-n", "htdemucs",
                                "-o", str(work / "stems"), str(source)], check=True)
                stems = work / "stems" / "htdemucs" / "source"
                out = engine.render(items, stems / "vocals.wav", stems / "no_vocals.wav", speak, work)
                usage[key] = used + length  # بنحسب الناجح بس
                usage[total_key] = usage.get(total_key, 0) + length
                return Response(out.read_bytes(), media_type="audio/mp4")

        return api
