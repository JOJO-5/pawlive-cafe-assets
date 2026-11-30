#!/usr/bin/env bash
set -uo pipefail
WORK=/work; OUT=/outputs
# Weights go on the container overlay (/work), NOT /gpuai/checkpoint: that path accepted the
# 20.9 GB diffusion model and then failed the 27.1 GB text encoder with "curl: (23) Failure
# writing output to destination" -- it is quota-capped, while /work has ~237 GB free. There is
# no cross-job reuse either way, so the only thing a bigger budget would buy is a retry saving
# 7 minutes of download.
MODELS=$WORK/models
mkdir -p "$WORK" "$OUT" "$MODELS"; cd "$WORK"
stamp(){ printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*"; }

stamp "env"
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader || true
free -g | head -2
df -h "$WORK" "$OUT" | tail -2

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq 2>&1 | tail -1
# build-essential/python3-dev are not optional here: H3's int8 convrot path hands a kernel to
# Triton, which JIT-compiles it and aborts with "Failed to find C compiler" without gcc and the
# matching Python headers. ffmpeg is the encoder SaveVideo falls back to.
apt-get install -qqy --no-install-recommends git curl ca-certificates libgl1 libglib2.0-0 \
  python3-venv python3-dev build-essential ffmpeg 2>&1 | tail -3
export CC=gcc CXX=g++

stamp "clone assets"
rm -rf assets
git clone --depth 1 https://github.com/JOJO-5/pawlive-cafe-assets.git assets 2>&1 | tail -1

REL=169fcf35a2fc163fec31338b816503ddac0d3fcf
REV=4b53a35191437de05370da548e59aeabe2a5a09a
REPO=https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/$REV

stamp "comfyui"
rm -rf comfy
mkdir -p comfy
curl -fsSL --retry 3 --max-time 300 "https://codeload.github.com/Comfy-Org/ComfyUI/tar.gz/$REL" -o comfy.tgz
tar -xzf comfy.tgz --strip-components=1 -C comfy
rm -rf venv
python3 -m venv --system-site-packages venv
venv/bin/python -c 'import torch;print("torch",torch.__version__,torch.version.cuda)'
venv/bin/python -m pip install -q --disable-pip-version-check --no-cache-dir -r comfy/requirements.txt 2>&1 | tail -3

stamp "drop torchaudio"
# Every installable torchaudio targets CUDA 13 and cannot load against this image's torch
# 2.13.0+cu126 (libcudart.so.13 missing). Nothing in a video-only graph uses it, so remove the
# package outright and make every import of it optional. "Absent" is a state transformers and
# importlib both handle correctly; a hand-built fake module is not.
SP=$(venv/bin/python -c 'import site;print(site.getsitepackages()[0])')
rm -rf "$SP"/torchaudio "$SP"/torchaudio-*.dist-info "$SP"/torchaudio*.egg-info "$SP"/pawlive_torchaudio_stub.pth
find "$SP" -maxdepth 1 -name 'torchaudio*' -print -delete 2>/dev/null || true
venv/bin/python -c 'import importlib.util as u; print("torchaudio present?", u.find_spec("torchaudio") is not None)'

python3 - "$WORK" <<'PYWRAP'
import io, os, re, sys
root = os.path.join(sys.argv[1], 'comfy')
MARK = 'pawlive optional'
pat = re.compile(r'^([ \t]*)(import[ \t]+torchaudio(?:\.\w+)*(?:[ \t]+as[ \t]+(\w+))?|from[ \t]+torchaudio\b.*)$')
patched = 0
for dirpath, dirnames, filenames in os.walk(root):
    for fn in filenames:
        if not fn.endswith('.py'):
            continue
        p = os.path.join(dirpath, fn)
        s = io.open(p, encoding='utf-8').read()
        if MARK in s:
            continue
        out, changed = [], False
        for line in s.split('\n'):
            m = pat.match(line)
            if m:
                indent, stmt, alias = m.group(1), m.group(2), m.group(3)
                fallback = alias or ('torchaudio' if stmt.startswith('import') else None)
                if stmt.startswith('from'):
                    fallback = (stmt.split(' import ')[-1].strip().split(' as ')[-1].strip()
                                if ' import ' in stmt else 'torchaudio')
                out.append('%stry:  # %s' % (indent, MARK))
                out.append('%s    %s' % (indent, stmt))
                out.append('%sexcept Exception:' % indent)
                out.append('%s    %s = None  # %s' % (indent, fallback, MARK))
                changed = True
            else:
                out.append(line)
        if changed:
            io.open(p, 'w', encoding='utf-8').write('\n'.join(out))
            patched += 1
            print('patched', os.path.relpath(p, root))
print('files patched:', patched)
PYWRAP

get(){ n=$1; s=$2; d=$3
  if [ ! -f "$d" ]; then
    stamp "dl $n"
    curl -fsSL --retry 3 --retry-delay 3 -C - -o "$d.part" "$REPO/$n" || { stamp "DL_FAILED $n"; rm -f "$d.part"; return 1; }
    sz=$(stat -c %s "$d.part")
    if [ "$sz" != "$s" ]; then stamp "SIZE_MISMATCH $n got=$sz want=$s"; rm -f "$d.part"; return 1; fi
    mv "$d.part" "$d"; stamp "ok $n"
  else
    stamp "cached $n"
  fi; }
get diffusion_models/minimax_h3_fl2va_pruned_int8_convrot.safetensors 20970379616 "$MODELS/minimax_h3_fl2va_pruned_int8_convrot.safetensors" || { stamp "ABORT weights"; exit 12; }
get text_encoders/qwen3vl_32b_minimax_h3_int8_convrot.safetensors 27141342152 "$MODELS/qwen3vl_32b_minimax_h3_int8_convrot.safetensors" || { stamp "ABORT weights"; exit 12; }
get vae/minimax_h3_video_vae_int8_convrot.safetensors 2811065184 "$MODELS/minimax_h3_video_vae_int8_convrot.safetensors" || { stamp "ABORT weights"; exit 12; }
df -h "$WORK" | tail -1
mkdir -p comfy/models/diffusion_models comfy/models/text_encoders comfy/models/vae
ln -sf "$MODELS/minimax_h3_fl2va_pruned_int8_convrot.safetensors" comfy/models/diffusion_models/
ln -sf "$MODELS/qwen3vl_32b_minimax_h3_int8_convrot.safetensors" comfy/models/text_encoders/
ln -sf "$MODELS/minimax_h3_video_vae_int8_convrot.safetensors" comfy/models/vae/

cp assets/daxiong-cafe-keyframe-*.png comfy/input/
# run_h3_cafe_actions.py resolves each action's reference/guide image as root/reference (root is
# the parent of comfy/), while ComfyUI's LoadImage resolves it as comfy/input/<name>. The same
# files have to sit in both places or the precheck fails before anything is submitted.
cp assets/daxiong-cafe-keyframe-*.png .
cp assets/daxiong-h3-api.json assets/run_h3_cafe_actions.py .
# 动作表：把所有 v* 表都拷过来，再确认本轮这张真的在（曾经写死 v5，换 v6 就 FileNotFoundError）
cp assets/daxiong_h3_cafe_actions_v*.json . 2>/dev/null || true
if [ ! -f "$ACTIONS" ]; then stamp "ACTIONS_MISSING $ACTIONS"; ls -1 assets/daxiong_h3_cafe_actions_*.json; exit 38; fi
stamp "inputs=$(ls comfy/input | wc -l)"

stamp "start comfyui"
( cd comfy && nohup ../venv/bin/python -u main.py --listen 127.0.0.1 --port 8188 --disable-auto-launch --disable-pinned-memory > ../comfyui.log 2>&1 & )
for i in $(seq 1 48); do
  if curl -sf -m 2 http://127.0.0.1:8188/system_stats >/dev/null 2>&1; then stamp "comfyui up after ~$((i*10))s"; break; fi
  sleep 10
done
if ! curl -sf -m 5 http://127.0.0.1:8188/system_stats >/dev/null 2>&1; then
  stamp "COMFYUI_FAILED"
  tail -30 comfyui.log
  cp comfyui.log "$OUT"/ 2>/dev/null || true; exit 15
fi

ACTIONS="${ACTIONS:-daxiong_h3_cafe_actions_v5.json}"
SMOKE="${SMOKE:-idle-v1}"
IDS="${IDS:-tilt-v1 squint-v1 laugh-v1 pawbeg-v1 earflick-v1 leanin-v1 yawn-v1 toast-v1 shy-v1 hearts-v1}"
stamp "actions=$ACTIONS smoke=$SMOKE ids=[$IDS]"

if [ "$SMOKE" = "none" ]; then
  stamp "SMOKE_SKIPPED (SMOKE=none)"
else
  stamp "smoke test ($SMOKE)"
  if venv/bin/python run_h3_cafe_actions.py . --actions "$ACTIONS" --workflow daxiong-h3-api.json --only "$SMOKE" > smoke.txt 2>&1; then
    stamp "SMOKE_OK"; cp -v comfy/output/*.mp4 "$OUT"/ 2>/dev/null || true
  else
    stamp "SMOKE_FAILED"; tail -40 smoke.txt; cp smoke.txt comfyui.log "$OUT"/ 2>/dev/null || true; exit 21
  fi
  cp smoke.txt "$OUT"/ 2>/dev/null || true
fi

for id in $IDS; do
  stamp "begin $id"
  if venv/bin/python run_h3_cafe_actions.py . --actions "$ACTIONS" --workflow daxiong-h3-api.json --only "$id" > "log_$id.txt" 2>&1; then
    stamp "done $id"
  else
    stamp "FAILED $id"; tail -12 "log_$id.txt"
  fi
  cp -v comfy/output/*.mp4 "$OUT"/ 2>/dev/null || true
  cp "log_$id.txt" "$OUT"/ 2>/dev/null || true
  stamp "outputs now: $(ls "$OUT"/*.mp4 2>/dev/null | wc -l) clips"
done
cp comfyui.log "$OUT"/ 2>/dev/null || true
CLIPS=$(ls "$OUT"/*.mp4 2>/dev/null | wc -l)
stamp "ALL_DONE clips=$CLIPS"
# 0 条也要以非 0 退出：否则 job 报 succeeded 而实际什么都没产出（本轮踩过）
if [ "$CLIPS" -eq 0 ]; then stamp "ZERO_CLIPS"; exit 41; fi
ls -lh "$OUT"
