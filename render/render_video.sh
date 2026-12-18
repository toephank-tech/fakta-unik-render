#!/usr/bin/env bash
# render_video.sh — parameterized V3-combo renderer for GitHub Actions.
#
# Pipeline (matches unique_facts_shorts SKILL.md + the #47 assemble scripts):
#   1. Remotion: render the motion composition in 900-frame chunks, --concurrency=1
#   2. Join the chunks, cut one 10.000s motion segment per motion scene
#   3. Pre-convert every AI clip to the target resolution / 30 fps
#   3b. Render every image scene with a Ken Burns zoompan (focus-centred,
#       1.00->2.00 zoom-in or 2.00->1.00 zoom-out, per-scene seconds)
#   4. Pass 1: concat FILTER re-encode (never the concat demuxer for the
#      final assembly — the demuxer -c copy path once produced a missing
#      scene + black tail on this pipeline)
#   5. Pass 2: burn ASS subtitles with the `ass` filter + mux final_mix audio
#      (optional music bed from config "music" + "music_db": looped, faded,
#      mixed music_db dB below the narration with amix normalize=0)
#   5b. Loudnorm two-pass to -14 LUFS / true peak <= -1 dB (measured, with
#       a volume trim + re-measure if TP is still above -1.0 dB)
#   6. QC with ffprobe (fail hard) + a warn-only per-scene movement check,
#      write qc_report.txt next to the finished MP4
#
# Inputs come from two places: the workflow_dispatch values (--comp --slug
# --duration --width --height --mode) and config.json inside the materials
# zip (written by package.sh on the VM). The two must agree; a mismatch
# fails fast so a wrong dispatch never renders the wrong video.
#
# Scene lengths: every scene in config.json may carry its own "seconds"
# (float). The total duration must equal the sum of the scene seconds
# (+/- 0.5s); a scene without "seconds" defaults to scene_seconds
# (default 10). Motion scenes are the exception: the Remotion comp timeline
# is 300 frames (10s) per motion scene, so a motion scene must be 10s.
#
# Usage:
#   bash render_video.sh --workdir DIR --remotion-dir DIR --comp ID --slug SLUG \
#     --duration SECONDS --width W --height H --mode full|smoke \
#     [--output NAME.mp4] [--outdir DIR] [--chunk-frames 900]
#
# Exit codes: 0 = rendered + QC passed; 1 = any step or QC check failed.
set -euo pipefail

# ---------------- arguments ----------------
WORKDIR=""; REMOTION_DIR=""; COMP=""; SLUG=""; DURATION=""; WIDTH=""; HEIGHT=""
MODE="full"; OUTPUT=""; OUTDIR=""; CHUNK_FRAMES=900
FPS=30; SCENE_SECONDS=10

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workdir)      WORKDIR="$2"; shift 2 ;;
    --remotion-dir) REMOTION_DIR="$2"; shift 2 ;;
    --comp)         COMP="$2"; shift 2 ;;
    --slug)         SLUG="$2"; shift 2 ;;
    --duration)     DURATION="$2"; shift 2 ;;
    --width)        WIDTH="$2"; shift 2 ;;
    --height)       HEIGHT="$2"; shift 2 ;;
    --mode)         MODE="$2"; shift 2 ;;
    --output)       OUTPUT="$2"; shift 2 ;;
    --outdir)       OUTDIR="$2"; shift 2 ;;
    --chunk-frames) CHUNK_FRAMES="$2"; shift 2 ;;
    *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
  esac
done

for v in WORKDIR REMOTION_DIR SLUG DURATION WIDTH HEIGHT OUTDIR; do
  if [[ -z "${!v}" ]]; then echo "ERROR: --$(echo "$v" | tr 'A-Z_' 'a-z-') is required" >&2; exit 2; fi
done
# COMP is optional: full-AI videos have no Remotion comp — pass --comp none
# (or omit it) and the Remotion render step is skipped entirely.
[[ -z "$COMP" ]] && COMP="none"
[[ "$MODE" == "full" || "$MODE" == "smoke" ]] || { echo "ERROR: --mode must be full|smoke" >&2; exit 2; }

BUILD="$OUTDIR/build"
mkdir -p "$OUTDIR" "$BUILD/conv" "$BUILD/seg" "$BUILD/chunks"
QC_REPORT="$OUTDIR/qc_report.txt"
: > "$QC_REPORT"

log() { echo "[$(date +%H:%M:%S)] $*"; }
fail() { echo "ERROR: $*" >&2; echo "FAIL: $*" >> "$QC_REPORT"; exit 1; }

# ffprobe helpers
probe_duration() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1"; }
within() { # within VALUE TARGET TOL  -> exit 0 when |VALUE-TARGET| <= TOL
  awk -v v="$1" -v t="$2" -v tol="$3" 'BEGIN { d = v - t; if (d < 0) d = -d; exit (d <= tol) ? 0 : 1 }'
}
check_duration() { # check_duration FILE EXPECTED TOL LABEL
  local d; d="$(probe_duration "$1")"
  if ! within "$d" "$2" "$3"; then fail "$4: duration $d s, expected $2 s (+/- $3) — $1"; fi
  log "$4 OK: ${d}s"
}

# Scene entries in CFG_SCENES look like "n:type:value:seconds" (ai/motion)
# or "n:image:file:seconds:focus_x:focus_y:direction" (image).
# parse_entry ENTRY sets S_N S_TYPE S_VAL S_SECS S_FX S_FY S_DIR.
parse_entry() {
  IFS=':' read -r S_N S_TYPE S_VAL S_SECS S_FX S_FY S_DIR <<< "$1"
}

log "== render_video.sh start: slug=$SLUG comp=$COMP ${WIDTH}x${HEIGHT} ${DURATION}s mode=$MODE =="
free -m | tee -a "$QC_REPORT"

# ---------------- read config.json ----------------
CONFIG="$WORKDIR/config.json"
[[ -f "$CONFIG" ]] || fail "config.json not found in $WORKDIR (materials zip layout wrong?)"
CFG_PY="$(python3 - "$CONFIG" <<'PYEOF'
import json, shlex, sys
cfg = json.load(open(sys.argv[1]))
def q(v): return shlex.quote(str(v))
print(f"CFG_SLUG={q(cfg['slug'])}")
print(f"CFG_COMP={q(cfg['comp'])}")
print(f"CFG_WIDTH={cfg['width']}")
print(f"CFG_HEIGHT={cfg['height']}")
print(f"CFG_FPS={cfg['fps']}")
print(f"CFG_DURATION={cfg['duration']}")
print(f"CFG_SCENE_COUNT={cfg['scene_count']}")
print(f"CFG_SCENE_SECONDS={cfg.get('scene_seconds', 10)}")
print(f"CFG_AUDIO={q(cfg['audio'])}")
print(f"CFG_SUBS={q(cfg['subs'])}")
print(f"CFG_OUTPUT={q(cfg['output'])}")
print(f"CFG_MUSIC={q(cfg.get('music', ''))}")
print(f"CFG_MUSIC_DB={cfg.get('music_db', -30)}")
default_ss = cfg.get('scene_seconds', 10)
scenes = sorted(cfg['scenes'], key=lambda s: s['n'])
parts = []
for s in scenes:
    secs = s.get('seconds', default_ss)
    if secs <= 0:
        raise SystemExit(f"scene {s['n']}: seconds must be > 0, got {secs}")
    if s['type'] == 'ai':
        parts.append(f"{s['n']}:ai:{s['file']}:{secs}")
    elif s['type'] == 'motion':
        # Remotion timeline is 300 frames (10s) per motion scene; a motion
        # scene with any other length cannot be cut from the comp.
        if abs(secs - 10) > 0.05:
            raise SystemExit(f"scene {s['n']}: motion scenes must be 10s (Remotion comp is 300 frames per motion scene), got {secs}")
        parts.append(f"{s['n']}:motion:{s['motion_index']}:{secs}")
    elif s['type'] == 'image':
        fx = s.get('focus_x', 0.5); fy = s.get('focus_y', 0.5)
        direction = s.get('direction', 'in')
        if not (0 <= fx <= 1 and 0 <= fy <= 1):
            raise SystemExit(f"scene {s['n']}: focus_x/focus_y must be 0..1, got {fx},{fy}")
        if direction not in ('in', 'out', 'zin', 'zout', 'left', 'right'):
            raise SystemExit(f"scene {s['n']}: direction must be in|out|zin|zout|left|right, got {direction}")
        parts.append(f"{s['n']}:image:{s['file']}:{secs}:{fx}:{fy}:{direction}")
    else:
        raise SystemExit(f"unknown scene type: {s['type']}")
print("CFG_SCENES=" + q(" ".join(parts)))
# sanity: scenes must cover 1..N exactly once, motion_index 1..M in order
ns = [s['n'] for s in scenes]
assert ns == list(range(1, len(scenes) + 1)), f"scene numbers must cover 1..{len(scenes)}: {ns}"
mi = [s['motion_index'] for s in scenes if s['type'] == 'motion']
assert mi == list(range(1, len(mi) + 1)), f"motion_index must be 1..{len(mi)} in order: {mi}"
# total duration must equal the sum of per-scene seconds (+/- 0.5s).
# Scenes without "seconds" default to scene_seconds (default 10).
total = sum(s.get('seconds', default_ss) for s in scenes)
assert abs(cfg['duration'] - total) <= 0.5, f"duration {cfg['duration']} != sum of scene seconds {total}"
# optional music bed: file in the materials zip + level in dB below narration
if cfg.get('music'):
    mdb = cfg.get('music_db', -30)
    assert -60 <= mdb <= 0, f"music_db must be -60..0, got {mdb}"
PYEOF
)" || fail "config.json parse failed (see the python error above)"
eval "$CFG_PY"

# ---------------- cross-check dispatch inputs vs config ----------------
[[ "$COMP" == "$CFG_COMP" ]]     || fail "dispatch comp ($COMP) != config comp ($CFG_COMP)"
[[ "$SLUG" == "$CFG_SLUG" ]]     || fail "dispatch slug ($SLUG) != config slug ($CFG_SLUG)"
within "$DURATION" "$CFG_DURATION" 0.5 \
  || fail "dispatch duration ($DURATION) != config duration ($CFG_DURATION) (+/- 0.5)"
[[ "$WIDTH" == "$CFG_WIDTH" ]]   || fail "dispatch width ($WIDTH) != config width ($CFG_WIDTH)"
[[ "$HEIGHT" == "$CFG_HEIGHT" ]] || fail "dispatch height ($HEIGHT) != config height ($CFG_HEIGHT)"
[[ "$CFG_FPS" == "30" ]]         || fail "config fps is $CFG_FPS; this pipeline only supports 30 fps"
[[ -z "$OUTPUT" ]] && OUTPUT="$CFG_OUTPUT"
[[ -f "$WORKDIR/$CFG_AUDIO" ]] || fail "audio file missing: $WORKDIR/$CFG_AUDIO"
[[ -f "$WORKDIR/$CFG_SUBS" ]]  || fail "subtitle file missing: $WORKDIR/$CFG_SUBS"
if [[ -n "$CFG_MUSIC" ]]; then
  [[ -f "$WORKDIR/$CFG_MUSIC" ]] || fail "music file missing: $WORKDIR/$CFG_MUSIC"
  log "music bed: $CFG_MUSIC at ${CFG_MUSIC_DB} dB below narration"
fi

# Subtitle sanity: PlayRes must match the target resolution, and a double
# backslash (\\N) in the ASS file shows up as a stray backslash on screen.
PLAYRES_X="$(grep -m1 '^PlayResX:' "$WORKDIR/$CFG_SUBS" | cut -d: -f2 | tr -d ' ')"
PLAYRES_Y="$(grep -m1 '^PlayResY:' "$WORKDIR/$CFG_SUBS" | cut -d: -f2 | tr -d ' ')"
[[ "$PLAYRES_X" == "$WIDTH" && "$PLAYRES_Y" == "$HEIGHT" ]] \
  || fail "subs.ass PlayRes is ${PLAYRES_X}x${PLAYRES_Y} but target is ${WIDTH}x${HEIGHT}"
if grep -q '\\\\N' "$WORKDIR/$CFG_SUBS"; then
  fail "subs.ass contains a double backslash (\\\\N) — fix it on the VM before rendering"
fi
log "config OK: $CFG_SCENE_COUNT scenes, duration=${CFG_DURATION}s, audio=$CFG_AUDIO, subs=$CFG_SUBS, output=$OUTPUT"

# ---------------- choose the scenes to render ----------------
# Full mode: every scene. Smoke mode: the FIRST TWO scenes in config order,
# whatever their type — the end-to-end test (Remotion + ffmpeg + ass burn
# when a motion scene is among them, ffmpeg + ass burn + audio mux otherwise).
SCENE_LIST="$CFG_SCENES"
EXPECTED_DURATION="$DURATION"
if [[ "$MODE" == "smoke" ]]; then
  SCENE_LIST="$(echo "$CFG_SCENES" | tr ' ' '\n' | head -n 2 | tr '\n' ' ')"
  [[ "$(echo "$SCENE_LIST" | wc -w)" -ge 2 ]] \
    || fail "smoke mode needs at least two scenes in config.json"
  EXPECTED_DURATION=0
  for entry in $SCENE_LIST; do
    parse_entry "$entry"
    EXPECTED_DURATION="$(awk -v a="$EXPECTED_DURATION" -v b="$S_SECS" 'BEGIN { printf "%.3f", a + b }')"
  done
  log "smoke mode: rendering first two scenes [$SCENE_LIST] (expected ${EXPECTED_DURATION}s)"
fi

# Which motion scenes are needed (motion_index values, 1-based in comp order)
MOTION_NEEDED=""
for entry in $SCENE_LIST; do
  parse_entry "$entry"
  [[ "$S_TYPE" == "motion" ]] && MOTION_NEEDED="$MOTION_NEEDED $S_VAL"
done
MOTION_NEEDED="$(echo "$MOTION_NEEDED" | xargs)"  # trim
TOTAL_MOTION_SCENES="$(echo "$CFG_SCENES" | tr ' ' '\n' | grep -c ':motion:' || true)"
log "motion scenes needed (motion_index): ${MOTION_NEEDED:-none} of $TOTAL_MOTION_SCENES total"

# ---------------- step 1: Remotion render (chunked, --concurrency=1) ----------------
# The motion comp is one continuous timeline: motion scene k occupies frames
# (k-1)*300 .. k*300-1 (30 fps x 10 s). Render in CHUNK_FRAMES blocks so peak
# memory stays low; chunk 0 always covers the first motion scene.
if [[ -n "$MOTION_NEEDED" ]]; then
  if [[ "$MODE" == "smoke" ]]; then
    # Only render up to the highest motion scene actually needed
    # (usually motion_index 1 -> frames 0-299).
    MAX_MOTION_IDX=0
    for entry in $SCENE_LIST; do
      parse_entry "$entry"
      if [[ "$S_TYPE" == "motion" && "$S_VAL" -gt "$MAX_MOTION_IDX" ]]; then MAX_MOTION_IDX="$S_VAL"; fi
    done
    MAX_FRAME=$(( MAX_MOTION_IDX * 300 - 1 ))
  else
    MAX_FRAME=$(( TOTAL_MOTION_SCENES * 300 - 1 ))
  fi
  cd "$REMOTION_DIR"
  CHUNK_I=0; START=0
  while (( START <= MAX_FRAME )); do
    END=$(( START + CHUNK_FRAMES - 1 ))
    (( END > MAX_FRAME )) && END=$MAX_FRAME
    CHUNK="$BUILD/chunks/motion_chunk_${CHUNK_I}.mp4"
    log "Remotion chunk $CHUNK_I: frames $START-$END -> $CHUNK"
    npx remotion render "$COMP" "$CHUNK" --frames="${START}-${END}" --concurrency=1
    check_duration "$CHUNK" "$(awk -v s="$START" -v e="$END" 'BEGIN { printf "%.3f", (e - s + 1) / 30 }')" 0.15 "remotion chunk $CHUNK_I"
    CHUNK_I=$(( CHUNK_I + 1 ))
    START=$(( END + 1 ))
  done
  cd - > /dev/null

  # ---------------- step 2: join chunks, cut motion segments ----------------
  if (( CHUNK_I > 1 )); then
    : > "$BUILD/chunks/list.txt"
    for (( i = 0; i < CHUNK_I; i++ )); do
      echo "file '$BUILD/chunks/motion_chunk_${i}.mp4'" >> "$BUILD/chunks/list.txt"
    done
    # Chunks are byte-identical encoder output from one Remotion render, so
    # the concat demuxer is safe here (the demuxer bug on this pipeline was
    # about joining heterogeneous AI + motion segments in the FINAL assembly).
    ffmpeg -y -v error -f concat -safe 0 -i "$BUILD/chunks/list.txt" -c copy "$BUILD/motion_full.mp4"
  else
    cp "$BUILD/chunks/motion_chunk_0.mp4" "$BUILD/motion_full.mp4"
  fi
  check_duration "$BUILD/motion_full.mp4" \
    "$(awk -v m="$MAX_FRAME" 'BEGIN { printf "%.3f", (m + 1) / 30 }')" 0.2 "joined motion"

  for entry in $SCENE_LIST; do
    parse_entry "$entry"
    [[ "$S_TYPE" == "motion" ]] || continue
    SSTART=$(( (S_VAL - 1) * 10 ))
    log "cut motion segment scene $S_N (motion_index $S_VAL, ${SSTART}s) -> seg/seg_s${S_N}.mp4"
    ffmpeg -y -v error -ss "$SSTART" -t 10 -i "$BUILD/motion_full.mp4" \
      -c:v libx264 -crf 18 -preset fast -pix_fmt yuv420p -an "$BUILD/seg/seg_s${S_N}.mp4"
    check_duration "$BUILD/seg/seg_s${S_N}.mp4" 10 0.05 "motion seg s${S_N}"
  done
fi

# ---------------- step 3: pre-convert AI clips ----------------
for entry in $SCENE_LIST; do
  parse_entry "$entry"
  [[ "$S_TYPE" == "ai" ]] || continue
  [[ -f "$WORKDIR/$S_VAL" ]] || fail "AI clip missing: $WORKDIR/$S_VAL (scene $S_N)"
  log "pre-convert AI clip scene $S_N ($S_VAL, ${S_SECS}s) -> conv/s${S_N}.mp4"
  ffmpeg -y -v error -i "$WORKDIR/$S_VAL" \
    -vf "fps=30,scale=${WIDTH}:${HEIGHT}" -r 30 \
    -c:v libx264 -crf 18 -preset fast -pix_fmt yuv420p -an "$BUILD/conv/s${S_N}.mp4"
  check_duration "$BUILD/conv/s${S_N}.mp4" "$S_SECS" 0.3 "AI clip s${S_N}"
done

# ---------------- step 3b: render image scenes (Ken Burns zoompan) ----------------
# Same zoompan logic as horror-bedtime-tier1 assemble_v3.py (visually
# validated, user-approved for a 1.00->2.00 zoom): upscale 2x with lanczos
# first so the 2.00x crop stays sharp, then zoompan with the window centred
# on the focus point (focus_x*iw, focus_y*ih) at full zoom, clamped in-frame.
# direction "in"  = zoom 1.00->2.00 towards the focus (z='1+on/N');
# direction "out" = zoom 2.00->1.00 away from the focus (z='2-on/N'),
# where on goes 0..N and N = frames-1, so the zoom lands exactly on
# 2.00 / 1.00 at the last frame.
for entry in $SCENE_LIST; do
  parse_entry "$entry"
  [[ "$S_TYPE" == "image" ]] || continue
  [[ -f "$WORKDIR/$S_VAL" ]] || fail "image missing: $WORKDIR/$S_VAL (scene $S_N)"
  [[ "$S_DIR" == "in" || "$S_DIR" == "out" || "$S_DIR" == "zin" || "$S_DIR" == "zout" || "$S_DIR" == "left" || "$S_DIR" == "right" ]] \
    || fail "image scene $S_N: direction must be in|out|zin|zout|left|right, got '$S_DIR'"
  FRAMES="$(awk -v s="$S_SECS" 'BEGIN { printf "%d", int(s * 30 + 0.5) }')"
  [[ "$FRAMES" -ge 2 ]] || fail "image scene $S_N: seconds $S_SECS too short (need >= 2 frames)"
  NFR=$(( FRAMES - 1 ))
  # Gentle lyric-video moves (additive, 18 Dec 2026): zin/zout = slow
  # 1.00<->1.22 zoom on the focus; left/right = constant 1.32 zoom with
  # the window panning across the frame (right: window moves right).
  if [[ "$S_DIR" == "in" ]]; then ZEXPR="z='1+on/${NFR}'"
  elif [[ "$S_DIR" == "out" ]]; then ZEXPR="z='2-on/${NFR}'"
  elif [[ "$S_DIR" == "zin" ]]; then ZEXPR="z='1+0.22*on/${NFR}'"
  elif [[ "$S_DIR" == "zout" ]]; then ZEXPR="z='1.22-0.22*on/${NFR}'"
  else ZEXPR="z='1.32'"; fi
  if [[ "$S_DIR" == "right" ]]; then
    XEXPR="x='min(max(${S_FX}*iw-iw/zoom/2,0.07*iw),iw-iw/zoom-0.07*iw)+(on/${NFR}-0.5)*0.14*iw'"
  elif [[ "$S_DIR" == "left" ]]; then
    XEXPR="x='min(max(${S_FX}*iw-iw/zoom/2,0.07*iw),iw-iw/zoom-0.07*iw)+(0.5-on/${NFR})*0.14*iw'"
  else
    XEXPR="x='min(max(${S_FX}*iw-iw/zoom/2,0),iw-iw/zoom)'"
  fi
  YEXPR="y='min(max(${S_FY}*ih-ih/zoom/2,0),ih-ih/zoom)'"
  VF="scale=$(( WIDTH * 2 )):$(( HEIGHT * 2 )):flags=lanczos,zoompan=${ZEXPR}:${XEXPR}:${YEXPR}:d=${FRAMES}:s=${WIDTH}x${HEIGHT}:fps=30"
  log "image scene $S_N ($S_VAL, ${S_SECS}s, ${S_DIR}, focus ${S_FX},${S_FY}) -> seg/seg_s${S_N}.mp4"
  ffmpeg -y -v error -loop 1 -i "$WORKDIR/$S_VAL" \
    -vf "$VF" -frames:v "$FRAMES" \
    -c:v libx264 -crf 18 -preset fast -pix_fmt yuv420p -an "$BUILD/seg/seg_s${S_N}.mp4"
  check_duration "$BUILD/seg/seg_s${S_N}.mp4" "$S_SECS" 0.15 "image seg s${S_N}"
done

# ---------------- step 4: pass 1 — concat FILTER re-encode ----------------
INPUTS=(); FILTER=""; IDX=0
for entry in $SCENE_LIST; do
  parse_entry "$entry"
  if [[ "$S_TYPE" == "ai" ]]; then SRC="$BUILD/conv/s${S_N}.mp4"; else SRC="$BUILD/seg/seg_s${S_N}.mp4"; fi
  [[ -f "$SRC" ]] || fail "segment missing for scene $S_N: $SRC"
  INPUTS+=(-i "$SRC")
  FILTER+="[${IDX}:v]fps=30,scale=${WIDTH}:${HEIGHT},setsar=1,setpts=PTS-STARTPTS[v${IDX}];"
  IDX=$(( IDX + 1 ))
done
LABELS=""; for (( j = 0; j < IDX; j++ )); do LABELS+="[v${j}]"; done
FILTER+="${LABELS}concat=n=${IDX}:v=1:a=0[vout]"
log "pass 1: concat filter, $IDX inputs -> silent.mp4 (threads 1)"
ffmpeg -y -v error -threads 1 "${INPUTS[@]}" \
  -filter_complex "$FILTER" -map "[vout]" \
  -c:v libx264 -crf 18 -preset fast -pix_fmt yuv420p -an "$BUILD/silent.mp4"
check_duration "$BUILD/silent.mp4" "$EXPECTED_DURATION" 0.15 "pass 1 silent"

# ---------------- step 5: pass 2 — burn ASS subtitles + mux audio ----------------
# With a music bed (config "music"): the bed is looped, trimmed to the video
# length, faded in/out, and mixed music_db dB below the narration with amix
# normalize=0 (relative levels preserved); the loudnorm step afterwards
# normalises the whole mix to -14 LUFS. Without music the old command runs.
FINAL="$OUTDIR/$OUTPUT"
if [[ -n "$CFG_MUSIC" ]]; then
  MUSIC_VOL="$(awk -v db="$CFG_MUSIC_DB" 'BEGIN { printf "%.6f", 10^(db/20) }')"
  MUSIC_FADE_OUT="$(awk -v d="$EXPECTED_DURATION" 'BEGIN { printf "%.3f", d - 3 }')"
  log "pass 2: ass burn + narration + music bed ($CFG_MUSIC at ${CFG_MUSIC_DB} dB, vol $MUSIC_VOL) -> $FINAL (threads 2)"
  ffmpeg -y -v error -threads 2 \
    -i "$BUILD/silent.mp4" -i "$WORKDIR/$CFG_AUDIO" \
    -stream_loop -1 -i "$WORKDIR/$CFG_MUSIC" \
    -filter_complex "[0:v]ass=$WORKDIR/$CFG_SUBS[vout];[1:a]anull[nar];[2:a]atrim=0:${EXPECTED_DURATION},afade=t=in:st=0:d=2,afade=t=out:st=${MUSIC_FADE_OUT}:d=3,volume=${MUSIC_VOL}[mus];[nar][mus]amix=inputs=2:duration=first:normalize=0[aout]" \
    -map "[vout]" -map "[aout]" \
    -c:v libx264 -crf 18 -preset fast -pix_fmt yuv420p \
    -c:a aac -b:a 192k -shortest -movflags +faststart "$FINAL"
else
  log "pass 2: ass burn + audio -> $FINAL (threads 2)"
  ffmpeg -y -v error -threads 2 \
    -i "$BUILD/silent.mp4" -i "$WORKDIR/$CFG_AUDIO" \
    -filter_complex "[0:v]ass=$WORKDIR/$CFG_SUBS[vout]" \
    -map "[vout]" -map 1:a \
    -c:v libx264 -crf 18 -preset fast -pix_fmt yuv420p \
    -c:a aac -b:a 192k -shortest -movflags +faststart "$FINAL"
fi

# ---------------- step 5b: loudnorm to -14 LUFS / TP <= -1 dB ----------------
# Two-pass loudnorm on $FINAL. The filter TP target is -2.0 dB because true
# peak rises a little after the AAC encode, so the filter aims 1 dB lower.
# Pass 1 measures; pass 2 applies the measured_* values with linear=true.
# The finished file is then measured again; if TP > -1.0 dB the peaks are
# limited to -1.60 dBFS with alimiter (audio only, video copy) and measured
# once more. A plain volume cut is NOT used here: it drops integrated
# loudness 1:1 with the peaks (e.g. TP -0.32 dB needed -0.78 dB, taking
# I from -14.17 to -14.99 LUFS — below the QC floor). A limiter only
# touches samples above the limit, so I barely moves (~0.16 dB in tests).
# level=false is REQUIRED: level=true would boost the signal instead.
# All measured values go to the QC report; the run FAILS (step 6) if the
# final result is outside -14 +/-0.5 LUFS or TP > -1.0 dB.
measure_loudnorm() { # measure_loudnorm FILE LOGFILE -> prints "input_i input_tp"
  ffmpeg -y -v info -i "$1" -vn \
    -af "loudnorm=I=-14:TP=-2.0:LRA=11:print_format=json" -f null - 2> "$2" \
    || return 1
  python3 - "$2" <<'PYEOF'
import json, re, sys
text = open(sys.argv[1]).read()
m = re.search(r'\{[^}]*"input_i"[^}]*\}', text, re.S)
if not m:
    raise SystemExit("loudnorm JSON not found in measure log")
j = json.loads(m.group(0))
print(j["input_i"], j["input_tp"])
PYEOF
}

LN_PASS1_LOG="$BUILD/loudnorm_pass1.log"
ffmpeg -y -v info -i "$FINAL" -vn \
  -af "loudnorm=I=-14:TP=-2.0:LRA=11:print_format=json" -f null - 2> "$LN_PASS1_LOG" \
  || fail "loudnorm pass 1 (measure) failed"
LN_PARSED="$(python3 - "$LN_PASS1_LOG" <<'PYEOF'
import json, re, shlex, sys
text = open(sys.argv[1]).read()
m = re.search(r'\{[^}]*"input_i"[^}]*\}', text, re.S)
if not m:
    raise SystemExit("loudnorm JSON not found in pass 1 log")
j = json.loads(m.group(0))
for k in ("input_i", "input_tp", "input_lra", "input_thresh", "target_offset"):
    print(f"LN_{k.upper()}={shlex.quote(j[k])}")
PYEOF
)" || fail "loudnorm pass 1: could not parse measured values"
eval "$LN_PARSED"
log "loudnorm pass 1 measured: I=${LN_INPUT_I} LUFS, TP=${LN_INPUT_TP} dB, LRA=${LN_INPUT_LRA}, thresh=${LN_INPUT_THRESH}, target_offset=${LN_TARGET_OFFSET}"

LN_TMP="$BUILD/loudnorm.mp4"
ffmpeg -y -v error -i "$FINAL" -map 0:v -map 0:a -c:v copy \
  -af "loudnorm=I=-14:TP=-2.0:LRA=11:measured_I=${LN_INPUT_I}:measured_TP=${LN_INPUT_TP}:measured_LRA=${LN_INPUT_LRA}:measured_thresh=${LN_INPUT_THRESH}:offset=${LN_TARGET_OFFSET}:linear=true" \
  -c:a aac -b:a 192k "$LN_TMP" || fail "loudnorm pass 2 failed"
mv "$LN_TMP" "$FINAL"
log "loudnorm pass 2 applied (linear=true)"

LN_FINAL_LOG="$BUILD/loudnorm_final.log"
LN_MEASURED="$(measure_loudnorm "$FINAL" "$LN_FINAL_LOG")" \
  || fail "loudnorm final measure failed"
read -r FINAL_I FINAL_TP <<< "$LN_MEASURED"
log "loudnorm final measured: I=${FINAL_I} LUFS, TP=${FINAL_TP} dB"

LN_TRIM_DB=""
if awk -v tp="$FINAL_TP" 'BEGIN { exit (tp > -1.0) ? 0 : 1 }'; then
  # Fixed -1.60 dBFS limit: true peak after the limiter + AAC re-encode lands
  # ~0.3-0.5 dB above the limit, so -1.60 keeps TP <= -1.0 dB with margin,
  # no matter how hot the input peaks were. (A limit derived from the
  # measured TP would be fragile because the AAC overshoot varies.)
  LN_TRIM_DB="1.60"
  log "loudnorm: TP ${FINAL_TP} dB > -1.0, limiting peaks to -1.60 dBFS (alimiter, audio only, video copy)"
  ffmpeg -y -v error -i "$FINAL" -map 0:v -map 0:a -c:v copy \
    -af "alimiter=limit=-1.60dB:level=false:attack=5:release=50" -c:a aac -b:a 192k "$LN_TMP" \
    || fail "loudnorm TP trim failed"
  mv "$LN_TMP" "$FINAL"
  LN_FINAL2_LOG="$BUILD/loudnorm_final2.log"
  LN_MEASURED="$(measure_loudnorm "$FINAL" "$LN_FINAL2_LOG")" \
    || fail "loudnorm post-trim measure failed"
  read -r FINAL_I FINAL_TP <<< "$LN_MEASURED"
  log "loudnorm after trim: I=${FINAL_I} LUFS, TP=${FINAL_TP} dB"
fi

# ---------------- step 6: QC ----------------
{
  echo "QC report — $SLUG ($MODE mode)"
  echo "comp: $COMP | ${WIDTH}x${HEIGHT} 30fps | expected: ${EXPECTED_DURATION}s"
  echo "output: $OUTPUT"
  if [[ -n "$CFG_MUSIC" ]]; then echo "music: $CFG_MUSIC at ${CFG_MUSIC_DB} dB below narration"; fi
  free -m
} >> "$QC_REPORT"

DUR="$(probe_duration "$FINAL")"
if ! within "$DUR" "$EXPECTED_DURATION" 0.15; then
  fail "QC duration: $DUR s, expected $EXPECTED_DURATION s"
fi
VINFO="$(ffprobe -v error -count_frames -select_streams v:0 \
  -show_entries stream=codec_name,width,height,r_frame_rate,nb_read_frames \
  -of csv=p=0 "$FINAL")"
IFS=',' read -r VCODEC VW VH VFPS VFRAMES <<< "$VINFO"
ACODEC="$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 "$FINAL")"
[[ "$VW" == "$WIDTH" && "$VH" == "$HEIGHT" ]] \
  || fail "QC resolution: ${VW}x${VH}, expected ${WIDTH}x${HEIGHT}"
[[ "$VFPS" == "30/1" ]] || fail "QC fps: $VFPS, expected 30/1"
EXPECTED_FRAMES="$(awk -v d="$EXPECTED_DURATION" 'BEGIN { printf "%d", int(d * 30 + 0.5) }')"
if ! within "$VFRAMES" "$EXPECTED_FRAMES" 5; then
  fail "QC frame count: $VFRAMES, expected $EXPECTED_FRAMES"
fi
[[ -n "$ACODEC" ]] || fail "QC: no audio stream in $FINAL"
{
  echo "duration: ${DUR}s (expected ${EXPECTED_DURATION}s)"
  echo "video: $VCODEC ${VW}x${VH} fps=$VFPS frames=$VFRAMES (expected $EXPECTED_FRAMES)"
  echo "audio: $ACODEC"
  echo "size: $(du -h "$FINAL" | cut -f1)"
  echo "loudnorm (target -14 LUFS, TP <= -1 dB):"
  echo "  pass 1 measured: I=${LN_INPUT_I} LUFS, TP=${LN_INPUT_TP} dB, LRA=${LN_INPUT_LRA}, thresh=${LN_INPUT_THRESH}, target_offset=${LN_TARGET_OFFSET}"
  echo "  pass 2: linear=true, filter TP target -2.0 dB"
  if [[ -n "$LN_TRIM_DB" ]]; then echo "  TP limiter applied: peaks capped at -${LN_TRIM_DB} dBFS (alimiter, audio only, video copy)"; fi
  echo "  final measured: I=${FINAL_I} LUFS, TP=${FINAL_TP} dB"
} >> "$QC_REPORT"
if ! within "$FINAL_I" "-14" 0.5; then
  fail "QC loudness: $FINAL_I LUFS, expected -14 +/- 0.5 LUFS"
fi
if awk -v tp="$FINAL_TP" 'BEGIN { exit (tp > -1.0) ? 0 : 1 }'; then
  fail "QC true peak: $FINAL_TP dB, expected <= -1.0 dB"
fi

# Movement check (warn-only): each scene block must actually move.
# Scene start offsets are cumulative sums of the per-scene seconds, so
# variable-length scenes are handled. Compare a frame at start+1s vs
# start+min(9, dur-1)s; PSNR < 5 dB (or identical frames) means the scene
# is effectively static.
{
  echo "movement check (PSNR frame+1s vs frame+min(9,dur-1)s per scene; warn if > 22 dB (high PSNR = near-static)):"
} >> "$QC_REPORT"
OFFSET=0
for entry in $SCENE_LIST; do
  parse_entry "$entry"
  n="$S_N"; DUR_S="$S_SECS"
  T0="$OFFSET"
  T2OFF="$(awk -v d="$DUR_S" 'BEGIN { m = d - 1; if (m > 9) m = 9; printf "%.3f", m }')"
  if awk -v o="$T2OFF" 'BEGIN { exit (o <= 1.0) ? 0 : 1 }'; then
    echo "  scene $n: SKIP movement check (scene ${DUR_S}s too short for a 1s-apart comparison)" >> "$QC_REPORT"
  else
    F1="$BUILD/qc_f1.png"; F2="$BUILD/qc_f2.png"
    ffmpeg -y -v error -ss "$(awk -v t="$T0" 'BEGIN { printf "%.3f", t + 1 }')" -i "$FINAL" -frames:v 1 "$F1"
    ffmpeg -y -v error -ss "$(awk -v t="$T0" -v o="$T2OFF" 'BEGIN { printf "%.3f", t + o }')" -i "$FINAL" -frames:v 1 "$F2"
    PSNR_OUT="$(ffmpeg -i "$F1" -i "$F2" -lavfi psnr -f null - 2>&1 | grep -o 'average:[0-9.]*\|average:inf' | head -1)"
    PSNR_VAL="${PSNR_OUT#average:}"
    if [[ "$PSNR_VAL" == "inf" ]]; then
      echo "  scene $n: WARN identical frames (PSNR inf) — static scene?" >> "$QC_REPORT"
    elif awk -v p="$PSNR_VAL" 'BEGIN { exit (p > 22) ? 0 : 1 }'; then
      echo "  scene $n: WARN low movement (PSNR ${PSNR_VAL} dB)" >> "$QC_REPORT"
    else
      echo "  scene $n: movement OK (PSNR ${PSNR_VAL} dB)" >> "$QC_REPORT"
    fi
  fi
  OFFSET="$(awk -v a="$OFFSET" -v b="$DUR_S" 'BEGIN { printf "%.3f", a + b }')"
done

echo "PASS" >> "$QC_REPORT"
log "== DONE: $FINAL (${DUR}s, ${VW}x${VH}, $VFRAMES frames, ${FINAL_I} LUFS / TP ${FINAL_TP} dB) — QC report: $QC_REPORT =="
cat "$QC_REPORT"
