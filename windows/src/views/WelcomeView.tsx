import { useEffect, useRef, useState } from "react";
import {
  closeWelcomeWindow,
  downloadDictationModel,
  getDictationStatus,
  getHookStatus,
  getSettings,
  onEvent,
  saveSettings,
} from "../lib/tauri";
import type { AppSettings, DictationStatus } from "../types/ochi";

type StepId = "shelf" | "voice" | "draw" | "ready";

interface StepSpec {
  id: StepId;
  eyebrow: string;
  title: string;
  sub: string;
  keys: { caps: string[]; times?: boolean; label: string; active?: boolean }[];
}

const STEPS: StepSpec[] = [
  {
    id: "shelf",
    eyebrow: "Clipboard",
    title: "Your clipboard lives in the eyes.",
    sub: "Hover the eyes or press Alt+Shift+K to open recent clips. Click any card to paste it back.",
    keys: [
      { caps: ["Alt", "Shift", "K"], label: "open shelf", active: true },
      { caps: ["Alt", "Shift", "V"], label: "paste plain text" },
    ],
  },
  {
    id: "voice",
    eyebrow: "Dictation",
    title: "Double-tap Control to dictate.",
    sub: "Speak naturally, then tap Ctrl twice again. Ochi transcribes locally and pastes where you were typing.",
    keys: [{ caps: ["Ctrl", "Ctrl"], label: "start / stop", active: true }],
  },
  {
    id: "draw",
    eyebrow: "Draw & Capture",
    title: "Draw on screen or record a clip.",
    sub: "Tap Shift twice to draw over any window. Tap Ctrl+Shift twice to record with system audio and mic.",
    keys: [
      { caps: ["Shift", "Shift"], label: "draw", active: true },
      { caps: ["Ctrl+Shift"], times: true, label: "record" },
      { caps: ["Ctrl+Alt+Shift", "4·5·7·8"], label: "snap / ocr" },
    ],
  },
  {
    id: "ready",
    eyebrow: "Setup",
    title: "Turn on what you use.",
    sub: "Everything stays on your PC. You can change any of these later in Settings.",
    keys: [],
  },
];

const SAMPLE_WORDS = "Hey, send me the new build when it finishes.".split(" ");

interface Spring {
  x: number;
  v: number;
  t: number;
}

const sp = (x: number): Spring => ({ x, v: 0, t: x });

export function WelcomeView() {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const stageRef = useRef<HTMLDivElement | null>(null);
  const svgRef = useRef<SVGSVGElement | null>(null);

  const [step, setStep] = useState(0);
  const [uiAwake, setUiAwake] = useState(false);
  const [copiedId, setCopiedId] = useState<string | null>(null);
  const [wordCount, setWordCount] = useState(0);
  const [strokes, setStrokes] = useState<string[]>([]);
  const activeStrokeRef = useRef<string | null>(null);
  const [activeStroke, setActiveStroke] = useState<string | null>(null);

  const [settings, setSettings] = useState<AppSettings | null>(null);
  const [dictation, setDictation] = useState<DictationStatus | null>(null);
  const [hookActive, setHookActive] = useState(true);
  const [replayNonce, setReplayNonce] = useState(0);

  const happyTriggerRef = useRef<(duration?: number, kick?: boolean) => void>(() => {});
  const blinkTriggerRef = useRef<() => void>(() => {});
  const wakeTriggerRef = useRef<() => void>(() => {});

  const refreshSetup = async () => {
    try {
      const [s, d, h] = await Promise.all([getSettings(), getDictationStatus(), getHookStatus()]);
      setSettings(s);
      setDictation(d);
      setHookActive(h.active);
    } catch {
      // Browser preview fallback
    }
  };

  useEffect(() => {
    void refreshSetup();
    let unlisten: (() => void) | undefined;
    onEvent("ochi://welcome-replay", () => {
      setStep(0);
      setStrokes([]);
      setReplayNonce((n) => n + 1);
    }).then((fn) => {
      unlisten = fn;
    });
    return () => unlisten?.();
  }, []);

  // Pure OLED Bloom + spring wake-up Canvas engine (pixel-identical to macOS)
  useEffect(() => {
    const cv = canvasRef.current;
    const stage = stageRef.current;
    if (!cv || !stage) return;
    const ctx = cv.getContext("2d");
    if (!ctx) return;

    const AMB = [224, 163, 46] as const;
    const cfg = {
      eyeW: 58,
      eyeH: 54,
      gap: 22,
      restY: 102,
      wakeY: 0.44,
      wakeS: 1.45,
      smile: 0.64,
      travel: 0.4,
      rollGaze: 0.05,
      layers: [
        { lv: 0, c: [255, 250, 240] as const, a: 0.22 },
        { lv: 1, c: [255, 236, 200] as const, a: 0.36 },
        { lv: 2, c: [255, 214, 150] as const, a: 0.58 },
        { lv: 3, c: [255, 190, 100] as const, a: 0.82 },
      ],
      halos: [
        { rx: 190, ry: 165, c: [255, 185, 95] as const, a: 0.36 },
        { rx: 340, ry: 270, c: AMB, a: 0.15 },
        { rx: 320, ry: 52, c: [255, 224, 174] as const, a: 0.24 },
      ],
    };

    let W = 720;
    let H = 648;
    let dpr = 1;
    let BW = 768;
    let BH = 640;

    const mk = () => {
      const c = document.createElement("canvas");
      return { c, x: c.getContext("2d")! };
    };
    const L = Array.from({ length: 6 }, mk);
    const U = Array.from({ length: 6 }, mk);
    const T = Array.from({ length: 6 }, mk);

    const S: Record<string, Spring> = {
      open: sp(0),
      smile: sp(0),
      squash: sp(1),
      gx: sp(0),
      gy: sp(0),
      roll: sp(0),
      glow: sp(0),
      wake: sp(0),
      posY: sp(285),
      scale: sp(1),
      bounce: sp(0),
    };
    const K: Record<string, [number, number]> = {
      open: [210, 13],
      smile: [240, 22],
      squash: [300, 13],
      gx: [110, 17],
      gy: [110, 17],
      roll: [150, 12],
      glow: [46, 9],
      wake: [60, 14],
      posY: [42, 12],
      scale: [70, 11],
      bounce: [330, 13],
    };

    let clock = 0;
    let events: [number, () => void][] = [];
    let awake = false;
    let happyUntil = 0;
    let blinkAt = -1;
    let nextBlink = 3;
    let wanderIn = 2;
    let pointer: { x: number; y: number } | null = null;
    let overEyes = false;

    const resize = () => {
      const r = stage.getBoundingClientRect();
      W = Math.max(320, r.width);
      H = Math.max(320, r.height);
      dpr = Math.min(2, window.devicePixelRatio || 1, Math.sqrt(1.5e6 / (W * H)));
      cv.width = Math.round(W * dpr);
      cv.height = Math.round(H * dpr);
      BW = Math.ceil(W / 64) * 64;
      BH = Math.ceil(H / 64) * 64;
      for (let i = 0; i < 6; i++) {
        for (const set of [L, U, T]) {
          set[i].c.width = BW >> (i + 1);
          set[i].c.height = BH >> (i + 1);
        }
      }
    };

    const blink = () => {
      if (blinkAt < 0) blinkAt = clock;
    };
    const happy = (d = 1.1, kick = true) => {
      happyUntil = clock + d;
      S.smile.t = cfg.smile;
      S.squash.t = 0.94;
      if (kick) {
        S.bounce.v -= 85;
        S.glow.v += 1.5;
      }
    };
    const wakeUp = () => {
      clock = 0;
      awake = false;
      happyUntil = 0;
      blinkAt = -1;
      nextBlink = 3;
      setUiAwake(false);
      for (const k in S) S[k].v = 0;
      const wy = H * cfg.wakeY;
      Object.assign(S.open, { x: 0, t: 0 });
      Object.assign(S.smile, { x: 0, t: 0 });
      Object.assign(S.squash, { x: 1, t: 1 });
      Object.assign(S.gx, { x: 0, t: 0 });
      Object.assign(S.gy, { x: 0, t: 0 });
      Object.assign(S.roll, { x: 0, t: 0 });
      Object.assign(S.glow, { x: 0, t: 0 });
      Object.assign(S.wake, { x: 0, t: 0 });
      Object.assign(S.posY, { x: wy, t: wy });
      Object.assign(S.scale, { x: cfg.wakeS, t: cfg.wakeS });
      Object.assign(S.bounce, { x: 0, t: 0 });
      events = [
        [0.2, () => (S.glow.t = 0.34)],
        [
          1.15,
          () => {
            S.glow.t = 0.75;
            S.wake.t = 0.3;
            S.open.t = 0.13;
          },
        ],
        [1.6, () => (S.open.t = 0.02)],
        [
          2.0,
          () => {
            S.open.t = 1;
            S.wake.t = 1;
            S.glow.t = 1;
            S.glow.v += 5;
            S.squash.v += 2.2;
            S.scale.v += 0.9;
          },
        ],
        [2.7, blink],
        [2.9, () => happy(0.8)],
        [
          3.55,
          () => {
            S.gx.t = -0.85;
            S.gy.t = 0.1;
          },
        ],
        [3.95, () => (S.gx.t = 0.85)],
        [
          4.35,
          () => {
            S.gx.t = 0;
            S.gy.t = 0.2;
            S.posY.t = cfg.restY;
            S.scale.t = 1;
            setUiAwake(true);
          },
        ],
        [
          4.9,
          () => {
            awake = true;
            happy(0.7, false);
          },
        ],
      ];
    };

    happyTriggerRef.current = happy;
    blinkTriggerRef.current = blink;
    wakeTriggerRef.current = wakeUp;

    const rr = (
      c: CanvasRenderingContext2D,
      x: number,
      y: number,
      w: number,
      h: number,
      r: number,
    ) => {
      r = Math.min(r, w / 2, h / 2);
      c.beginPath();
      c.moveTo(x + r, y);
      c.arcTo(x + w, y, x + w, y + h, r);
      c.arcTo(x + w, y + h, x, y + h, r);
      c.arcTo(x, y + h, x, y, r);
      c.arcTo(x, y, x + w, y, r);
      c.closePath();
    };

    const blinkMul = () => {
      if (blinkAt < 0) return 1;
      const p = clock - blinkAt;
      if (p < 0.075) return 1 - 0.97 * (p / 0.075) ** 2;
      if (p < 0.1) return 0.03;
      if (p < 0.25) {
        const u = (p - 0.1) / 0.15;
        return 0.03 + 0.97 * (1 - (1 - u) ** 3);
      }
      blinkAt = -1;
      return 1;
    };

    const pairCentre = () => ({
      x: W / 2 + S.gx.x * cfg.eyeW * S.scale.x * cfg.travel,
      y: S.posY.x + S.gy.x * cfg.eyeH * S.scale.x * 0.3 + S.bounce.x,
    });

    const drawEyes = (c: CanvasRenderingContext2D, k: number, fill: string) => {
      const s = S.scale.x;
      const w0 = cfg.eyeW * s;
      const h0 = cfg.eyeH * s;
      const gap = cfg.gap * s;
      const asleep = 1 - Math.min(1, Math.max(0, S.wake.x));
      const breath = 1 + asleep * 0.03 * Math.sin(clock * 1.5);
      const open = Math.max(0, S.open.x) * blinkMul();
      const smile = Math.max(0, S.smile.x);
      const gx = S.gx.x;
      const p = pairCentre();
      c.save();
      c.scale(k, k);
      c.translate(p.x, p.y);
      c.rotate(S.roll.x);
      c.fillStyle = fill;
      for (const side of [-1, 1]) {
        const near = 1 + side * gx * 0.1;
        const w = w0 * near * (1 + (1 - S.squash.x) * 0.6) * (1 + asleep * 0.06);
        const h = Math.max(Math.max(2, h0 * 0.045), h0 * near * S.squash.x * breath * open);
        const x = side * (gap / 2 + w0 / 2) - gx * w0 * 0.05;
        c.save();
        rr(c, x - w / 2, -h / 2, w, h, Math.min(w, h) * 0.37);
        c.clip();
        c.beginPath();
        c.rect(x - w, -h, w * 2, h * 2);
        if (smile > 0.01) {
          const rise = h * 0.9 - smile * h * 0.55;
          c.ellipse(x, rise, w * 0.72, h * 0.6, 0, 0, Math.PI * 2);
        }
        c.fill("evenodd");
        c.restore();
      }
      c.restore();
    };

    const soften = (
      l: { c: HTMLCanvasElement; x: CanvasRenderingContext2D },
      t: { c: HTMLCanvasElement; x: CanvasRenderingContext2D },
      o: number,
      axial?: boolean,
    ) => {
      const d = axial
        ? [
            [o, 0],
            [-o, 0],
            [0, o],
            [0, -o],
          ]
        : [
            [-o, -o],
            [o, -o],
            [-o, o],
            [o, o],
          ];
      t.x.globalCompositeOperation = "copy";
      t.x.globalAlpha = 0.25;
      t.x.drawImage(l.c, d[0][0], d[0][1]);
      t.x.globalCompositeOperation = "lighter";
      for (let i = 1; i < 4; i++) t.x.drawImage(l.c, d[i][0], d[i][1]);
      l.x.globalCompositeOperation = "copy";
      l.x.globalAlpha = 1;
      l.x.drawImage(t.c, 0, 0);
    };

    const raise = (src: HTMLCanvasElement, lv: number) => {
      let j = lv;
      let n = 0;
      if (lv === 0) {
        U[0].x.globalCompositeOperation = "copy";
        U[0].x.drawImage(src, 0, 0);
        return U[0];
      }
      while (j > 0 && n < 3) {
        j--;
        n++;
        const d = U[j];
        d.x.globalCompositeOperation = "copy";
        d.x.drawImage(src, 0, 0, d.c.width, d.c.height);
        src = d.c;
      }
      return U[j];
    };

    const tint = (
      b: { c: HTMLCanvasElement; x: CanvasRenderingContext2D },
      c: readonly [number, number, number],
    ) => {
      b.x.globalCompositeOperation = "source-in";
      b.x.fillStyle = `rgb(${c[0]},${c[1]},${c[2]})`;
      b.x.fillRect(0, 0, b.c.width, b.c.height);
    };

    const add = (
      b: { c: HTMLCanvasElement },
      a: number,
      x: number,
      y: number,
      w: number,
      h: number,
    ) => {
      ctx.globalCompositeOperation = "lighter";
      while (a > 0.003) {
        ctx.globalAlpha = Math.min(1, a);
        ctx.drawImage(b.c, x, y, w, h);
        a -= 1;
      }
      ctx.globalAlpha = 1;
    };

    const renderFrame = () => {
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.globalCompositeOperation = "source-over";
      ctx.globalAlpha = 1;
      ctx.fillStyle = "#000";
      ctx.fillRect(0, 0, W, H);

      const wake = Math.min(1, Math.max(0, S.wake.x));
      const breath = 1 + (1 - wake) * 0.3 * Math.sin(clock * 1.5) + wake * 0.035 * Math.sin(clock * 1.1);
      const g = Math.min(1.45, Math.max(0, S.glow.x) * breath * (1 + Math.max(0, S.smile.x) * 0.3));
      const p = pairCentre();

      L[0].x.setTransform(1, 0, 0, 1, 0, 0);
      L[0].x.globalCompositeOperation = "source-over";
      L[0].x.globalAlpha = 1;
      L[0].x.clearRect(0, 0, L[0].c.width, L[0].c.height);
      drawEyes(L[0].x, 0.5, "#fff");
      for (let i = 1; i < 6; i++) {
        L[i].x.globalCompositeOperation = "copy";
        L[i].x.globalAlpha = 1;
        L[i].x.drawImage(L[i - 1].c, 0, 0, L[i].c.width, L[i].c.height);
      }
      soften(L[0], T[0], 1.2);
      for (let i = 1; i < 6; i++) {
        soften(L[i], T[i], 1);
        soften(L[i], T[i], 1.5, true);
        if (i > 1) {
          soften(L[i], T[i], 2.1);
          soften(L[i], T[i], 2.9, true);
        }
        if (i > 3) soften(L[i], T[i], 3.2);
      }

      ctx.imageSmoothingEnabled = true;
      ctx.imageSmoothingQuality = "high";
      for (const ly of cfg.layers) {
        const warm = ly.c[2] < 200 ? 1 : wake;
        const a = ly.a * g * (0.4 + 0.6 * warm);
        if (a < 0.004) continue;
        const b = raise(L[ly.lv].c, ly.lv);
        tint(b, ly.c);
        add(b, a, 0, 0, BW, BH);
      }

      const lit =
        g * Math.min(1.1, 0.3 + 0.7 * Math.max(0, S.open.x) * blinkMul()) * (0.35 + 0.65 * wake);
      ctx.globalCompositeOperation = "lighter";
      for (const h of cfg.halos) {
        const a = h.a * lit;
        if (a < 0.003) continue;
        const c = h.c.join(",");
        ctx.save();
        ctx.translate(p.x, p.y);
        ctx.scale(h.rx, h.ry);
        const gr = ctx.createRadialGradient(0, 0, 0, 0, 0, 1);
        gr.addColorStop(0, `rgba(${c},${a})`);
        gr.addColorStop(0.22, `rgba(${c},${a * 0.52})`);
        gr.addColorStop(0.5, `rgba(${c},${a * 0.16})`);
        gr.addColorStop(0.78, `rgba(${c},${a * 0.03})`);
        gr.addColorStop(1, `rgba(${c},0)`);
        ctx.fillStyle = gr;
        ctx.fillRect(-1, -1, 2, 2);
        ctx.restore();
      }

      ctx.globalCompositeOperation = "multiply";
      const fx = ctx.createLinearGradient(0, 0, W, 0);
      fx.addColorStop(0, "#000");
      fx.addColorStop(0.12, "#fff");
      fx.addColorStop(0.88, "#fff");
      fx.addColorStop(1, "#000");
      ctx.fillStyle = fx;
      ctx.fillRect(0, 0, W, H);
      const fy = ctx.createLinearGradient(0, 0, 0, H);
      fy.addColorStop(0, "#000");
      fy.addColorStop(0.06, "#fff");
      fy.addColorStop(0.82, "#fff");
      fy.addColorStop(1, "#000");
      ctx.fillStyle = fy;
      ctx.fillRect(0, 0, W, H);

      const hot = Math.min(1, wake * 1.7);
      const mix = (a: number, b: number) => Math.round(a + (b - a) * hot);
      ctx.globalCompositeOperation = "source-over";
      ctx.globalAlpha = 0.5 + 0.5 * wake;
      drawEyes(ctx, 1, `rgb(255,${mix(176, 255)},${mix(96, 255)})`);
      ctx.globalAlpha = 1;
    };

    const tick = (dt: number) => {
      clock += dt;
      while (events.length && events[0][0] <= clock) {
        events.shift()![1]();
      }
      if (happyUntil && clock > happyUntil) {
        happyUntil = 0;
        S.smile.t = 0;
        S.squash.t = 1;
      }
      if (awake) {
        nextBlink -= dt;
        if (nextBlink <= 0) {
          blink();
          nextBlink = Math.random() < 0.18 ? 0.32 : 2.4 + Math.random() * 3.6;
        }
        if (pointer) {
          S.gx.t = Math.max(-1, Math.min(1, (pointer.x - W / 2) / (W * 0.36)));
          S.gy.t = Math.max(-0.6, Math.min(1, (pointer.y - S.posY.x) / (H * 0.5)));
        } else {
          wanderIn -= dt;
          if (wanderIn <= 0) {
            wanderIn = 1.4 + Math.random() * 2.6;
            S.gx.t = (Math.random() - 0.5) * 1.1;
            S.gy.t = 0.15 + Math.random() * 0.6;
          }
        }
        S.open.t = overEyes ? 1.08 : happyUntil ? 0.9 : 1;
        S.scale.t = overEyes ? 1.05 : 1;
      }
      S.roll.t = S.gx.x * cfg.rollGaze;
      for (const k in S) {
        const s = S[k];
        const [st, da] = K[k];
        s.v += (st * (s.t - s.x) - da * s.v) * dt;
        s.x += s.v * dt;
      }
    };

    const onMove = (e: PointerEvent) => {
      const r = stage.getBoundingClientRect();
      pointer = { x: e.clientX - r.left, y: e.clientY - r.top };
      const p = pairCentre();
      overEyes =
        awake &&
        Math.abs(pointer.x - p.x) < cfg.eyeW * 1.5 + cfg.gap &&
        Math.abs(pointer.y - p.y) < cfg.eyeH * 1.1;
    };
    const onLeave = () => {
      pointer = null;
      overEyes = false;
    };
    const onDown = () => {
      if (overEyes) {
        blink();
        happy(1.2);
      }
    };

    stage.addEventListener("pointermove", onMove);
    stage.addEventListener("pointerleave", onLeave);
    stage.addEventListener("pointerdown", onDown);

    const ro = new ResizeObserver(resize);
    ro.observe(stage);
    resize();
    wakeUp();

    let raf = 0;
    let last = performance.now();
    const frame = (now: number) => {
      const dt = Math.min(0.05, (now - last) / 1000);
      last = now;
      const n = Math.max(1, Math.round(dt * 240));
      for (let i = 0; i < n; i++) tick(dt / n);
      // Once awake, the eyes only move in the window being used: a tour left open must cost nothing.
      if (awake && !document.hasFocus()) {
        blinkAt = -1;
        renderFrame();
        raf = 0;
        return;
      }
      renderFrame();
      raf = requestAnimationFrame(frame);
    };
    raf = requestAnimationFrame(frame);

    const resume = () => {
      if (raf !== 0) return;
      last = performance.now();
      raf = requestAnimationFrame(frame);
    };
    window.addEventListener("focus", resume);

    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("focus", resume);
      ro.disconnect();
      stage.removeEventListener("pointermove", onMove);
      stage.removeEventListener("pointerleave", onLeave);
      stage.removeEventListener("pointerdown", onDown);
    };
  }, [replayNonce]);

  // Step 2 voice transcript word-by-word reveal
  useEffect(() => {
    if (step !== 1) {
      setWordCount(0);
      return;
    }
    let cancelled = false;
    let timer = 0;
    let count = 0;
    const loop = () => {
      if (cancelled) return;
      if (count < SAMPLE_WORDS.length) {
        count += 1;
        setWordCount(count);
        timer = window.setTimeout(loop, 230);
      } else {
        timer = window.setTimeout(() => {
          if (cancelled) return;
          count = 0;
          setWordCount(0);
          timer = window.setTimeout(loop, 650);
        }, 2100);
      }
    };
    timer = window.setTimeout(loop, 350);
    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [step]);

  const go = (next: number) => {
    setStep(Math.max(0, Math.min(3, next)));
    blinkTriggerRef.current();
    window.setTimeout(() => happyTriggerRef.current(0.85, true), 120);
  };

  const handleToggleStartup = async () => {
    if (!settings) return;
    const updated = { ...settings, launchAtLogin: !settings.launchAtLogin };
    setSettings(updated);
    happyTriggerRef.current(0.8, true);
    try {
      const saved = await saveSettings(updated);
      setSettings(saved);
    } catch {
      // Browser preview
    }
  };

  const handleDownloadModel = async () => {
    happyTriggerRef.current(1.0, true);
    try {
      await downloadDictationModel();
      await refreshSetup();
    } catch {
      // Browser preview
    }
  };

  const cur = STEPS[step];

  return (
    <div
      ref={stageRef}
      style={{
        position: "relative",
        width: "100%",
        height: "100%",
        background: "#000",
        color: "#fff",
        overflow: "hidden",
        userSelect: "none",
      }}
    >
      <canvas
        ref={canvasRef}
        style={{ position: "absolute", inset: 0, width: "100%", height: "100%", display: "block" }}
      />

      {/* Drag region + subtle Replay & Close buttons */}
      <div
        data-tauri-drag-region
        style={{
          position: "absolute",
          top: 0,
          left: 0,
          right: 0,
          height: 44,
          display: "flex",
          alignItems: "center",
          justifyContent: "flex-end",
          gap: 8,
          padding: "0 16px",
          zIndex: 5,
        }}
      >
        <button
          onClick={() => {
            setStep(0);
            setStrokes([]);
            wakeTriggerRef.current();
          }}
          style={{
            border: "1px solid rgba(255,255,255,0.10)",
            background: "transparent",
            color: "rgba(255,255,255,0.42)",
            fontSize: 11,
            padding: "4px 10px",
            borderRadius: 999,
            cursor: "pointer",
            opacity: uiAwake ? 1 : 0,
            transition: "opacity 350ms ease",
          }}
        >
          Replay
        </button>
        <button
          aria-label="Close welcome"
          onClick={() => void closeWelcomeWindow()}
          style={{
            border: "1px solid rgba(255,255,255,0.10)",
            background: "transparent",
            color: "rgba(255,255,255,0.48)",
            width: 24,
            height: 24,
            borderRadius: 999,
            cursor: "pointer",
            fontSize: 12,
            display: "grid",
            placeItems: "center",
          }}
        >
          ✕
        </button>
      </div>

      {/* Main step UI */}
      <div
        style={{
          position: "absolute",
          inset: 0,
          padding: "184px 32px 24px",
          display: "flex",
          flexDirection: "column",
          alignItems: "center",
          textAlign: "center",
          opacity: uiAwake ? 1 : 0,
          transform: uiAwake ? "none" : "translateY(10px)",
          transition: "opacity 500ms ease, transform 500ms ease",
          pointerEvents: uiAwake ? "auto" : "none",
        }}
      >
        <div
          style={{
            fontFamily: "var(--font-mono)",
            fontSize: 10.5,
            fontWeight: 500,
            letterSpacing: "0.16em",
            textTransform: "uppercase",
            color: "#E0A32E",
            marginBottom: 10,
          }}
        >
          {cur.eyebrow}
        </div>
        <h2
          style={{
            margin: 0,
            fontSize: 27,
            fontWeight: 400,
            letterSpacing: "-0.022em",
            lineHeight: 1.18,
          }}
        >
          {cur.title}
        </h2>
        <p
          style={{
            margin: "8px 0 0",
            fontSize: 13.5,
            lineHeight: 1.5,
            color: "rgba(255,255,255,0.64)",
            maxWidth: 460,
          }}
        >
          {cur.sub}
        </p>

        {/* Keycaps row */}
        {cur.keys.length > 0 && (
          <div style={{ display: "flex", gap: 16, marginTop: 18 }}>
            {cur.keys.map((g, gi) => (
              <div
                key={gi}
                style={{ display: "flex", flexDirection: "column", alignItems: "center", gap: 6 }}
              >
                <div style={{ display: "flex", alignItems: "center", gap: 4 }}>
                  {g.caps.map((cap, ci) => (
                    <span
                      key={ci}
                      style={{
                        minWidth: 30,
                        height: 30,
                        padding: "0 8px",
                        borderRadius: 8,
                        display: "grid",
                        placeItems: "center",
                        fontSize: 12,
                        fontWeight: 500,
                        background:
                          "linear-gradient(180deg, rgba(255,255,255,0.11), rgba(255,255,255,0.025))",
                        border: g.active
                          ? "1px solid rgba(255,224,160,0.65)"
                          : "1px solid rgba(255,255,255,0.13)",
                        boxShadow: g.active ? "0 0 18px rgba(224,163,46,0.52)" : "none",
                      }}
                    >
                      {cap}
                    </span>
                  ))}
                  {g.times && (
                    <span style={{ fontSize: 11, color: "rgba(255,255,255,0.42)", marginLeft: 2 }}>
                      × 2
                    </span>
                  )}
                </div>
                <span
                  style={{
                    fontFamily: "var(--font-mono)",
                    fontSize: 9.5,
                    letterSpacing: "0.1em",
                    textTransform: "uppercase",
                    color: g.active ? "rgba(255,224,160,0.88)" : "rgba(255,255,255,0.4)",
                  }}
                >
                  {g.label}
                </span>
              </div>
            ))}
          </div>
        )}

        {/* Interactive Demo Area */}
        <div
          style={{
            flex: 1,
            width: "100%",
            maxWidth: 584,
            display: "flex",
            flexDirection: "column",
            justifyContent: "center",
            marginTop: 12,
          }}
        >
          {step === 0 && (
            <div style={{ display: "grid", gridTemplateColumns: "repeat(4, 1fr)", gap: 11 }}>
              {[
                {
                  id: "note",
                  kind: "NOTE",
                  age: "2m",
                  bg: "rgba(16,16,20,0.92)",
                  body: (
                    <span style={{ fontSize: 11, lineHeight: 1.42, color: "rgba(255,255,255,0.86)" }}>
                      Meet at 2pm by the coffee bar — bring the new build.
                    </span>
                  ),
                },
                {
                  id: "color",
                  kind: "COLOR",
                  age: "8m",
                  bg: "linear-gradient(155deg, #6366F1, #4338CA)",
                  body: (
                    <span
                      style={{
                        marginTop: "auto",
                        fontFamily: "var(--font-mono)",
                        fontSize: 12,
                        fontWeight: 600,
                      }}
                    >
                      #4F46E5
                    </span>
                  ),
                },
                {
                  id: "code",
                  kind: "SWIFT",
                  age: "14m",
                  bg: "#0E0F14",
                  body: (
                    <div
                      style={{
                        fontFamily: "var(--font-mono)",
                        fontSize: 10,
                        lineHeight: 1.5,
                        color: "rgba(255,255,255,0.86)",
                      }}
                    >
                      <div>
                        <span style={{ color: "#C98BE0" }}>func</span>{" "}
                        <span style={{ color: "#6FB6EF" }}>wake</span>() {"{"}
                      </div>
                      <div>
                        {"  "}eyes.<span style={{ color: "#6FB6EF" }}>open</span>()
                      </div>
                      <div>
                        {"  "}
                        <span style={{ color: "#C98BE0" }}>return</span>{" "}
                        <span style={{ color: "#9CCC7F" }}>.ok</span>
                      </div>
                      <div>{"}"}</div>
                    </div>
                  ),
                },
                {
                  id: "image",
                  kind: "IMAGE",
                  age: "1h",
                  bg: "radial-gradient(circle at 74% 30%, rgba(255,222,148,.9) 0 10px, transparent 28px), linear-gradient(155deg, #2B3054 0%, #5B3E69 48%, #C47A58 100%)",
                  body: (
                    <span
                      style={{
                        marginTop: "auto",
                        alignSelf: "flex-start",
                        fontFamily: "var(--font-mono)",
                        fontSize: 8.5,
                        fontWeight: 600,
                        letterSpacing: "0.08em",
                        padding: "2px 6px",
                        borderRadius: 99,
                        background: "rgba(0,0,0,0.58)",
                        border: "1px solid rgba(255,255,255,0.22)",
                      }}
                    >
                      OCR TEXT
                    </span>
                  ),
                },
              ].map((card) => {
                const hit = copiedId === card.id;
                return (
                  <button
                    key={card.id}
                    onClick={() => {
                      setCopiedId(card.id);
                      happyTriggerRef.current(0.85, true);
                      window.setTimeout(
                        () => setCopiedId((prev) => (prev === card.id ? null : prev)),
                        800,
                      );
                    }}
                    style={{
                      height: 132,
                      borderRadius: 14,
                      padding: 4,
                      textAlign: "left",
                      display: "flex",
                      flexDirection: "column",
                      position: "relative",
                      overflow: "hidden",
                      cursor: "pointer",
                      color: "#fff",
                      background:
                        "linear-gradient(180deg, rgba(255,248,236,0.10), rgba(255,255,255,0.02))",
                      border: hit
                        ? "1px solid rgba(224,163,46,0.8)"
                        : "1px solid rgba(255,255,255,0.11)",
                    }}
                  >
                    <div
                      style={{
                        flex: 1,
                        borderRadius: 10,
                        padding: "9px 10px",
                        display: "flex",
                        flexDirection: "column",
                        background: card.bg,
                        overflow: "hidden",
                      }}
                    >
                      {card.body}
                    </div>
                    <div
                      style={{
                        height: 23,
                        padding: "0 7px",
                        display: "flex",
                        alignItems: "center",
                        justifyContent: "space-between",
                        fontFamily: "var(--font-mono)",
                        fontSize: 9.5,
                        color: "rgba(255,255,255,0.46)",
                      }}
                    >
                      <span>{card.kind}</span>
                      <span>{card.age}</span>
                    </div>
                    {hit && (
                      <div
                        style={{
                          position: "absolute",
                          inset: 0,
                          background: "rgba(0,0,0,0.84)",
                          display: "grid",
                          placeItems: "center",
                          fontSize: 12,
                          fontWeight: 500,
                        }}
                      >
                        Pasted ✓
                      </div>
                    )}
                  </button>
                );
              })}
            </div>
          )}

          {step === 1 && (
            <div style={{ display: "flex", flexDirection: "column", alignItems: "center", gap: 16 }}>
              <div
                style={{
                  display: "flex",
                  alignItems: "center",
                  gap: 4,
                  height: 56,
                  padding: "0 24px",
                  borderRadius: 999,
                  border: "1px solid rgba(255,255,255,0.10)",
                  boxShadow: "0 0 28px rgba(224,163,46,0.28)",
                }}
              >
                {Array.from({ length: 28 }, (_, i) => {
                  const h = 8 + Math.round(Math.abs(Math.sin(i * 0.72 + wordCount)) * 28);
                  return (
                    <span
                      key={i}
                      style={{
                        width: 3,
                        height: h,
                        borderRadius: 3,
                        background: "linear-gradient(180deg, #fff, #ffd591)",
                        boxShadow: "0 0 8px rgba(224,163,46,0.85)",
                        transition: "height 160ms ease",
                      }}
                    />
                  );
                })}
              </div>
              <div style={{ fontSize: 17, minHeight: 24 }}>
                {SAMPLE_WORDS.slice(0, wordCount).join(" ")}
              </div>
              <div
                style={{
                  fontFamily: "var(--font-mono)",
                  fontSize: 10,
                  letterSpacing: "0.14em",
                  textTransform: "uppercase",
                  color: "rgba(255,255,255,0.4)",
                }}
              >
                100% ON-DEVICE
              </div>
            </div>
          )}

          {step === 2 && (
            <svg
              ref={svgRef}
              viewBox="0 0 584 164"
              style={{ width: "100%", height: 158, cursor: "crosshair", touchAction: "none" }}
              onPointerDown={(e) => {
                const svg = svgRef.current;
                if (!svg) return;
                const r = svg.getBoundingClientRect();
                const x = ((e.clientX - r.left) / r.width) * 584;
                const y = ((e.clientY - r.top) / r.height) * 164;
                const pt = `${x.toFixed(1)},${y.toFixed(1)}`;
                activeStrokeRef.current = pt;
                setActiveStroke(pt);
              }}
              onPointerMove={(e) => {
                if (!activeStrokeRef.current || !svgRef.current) return;
                const r = svgRef.current.getBoundingClientRect();
                const x = ((e.clientX - r.left) / r.width) * 584;
                const y = ((e.clientY - r.top) / r.height) * 164;
                const next = `${activeStrokeRef.current} ${x.toFixed(1)},${y.toFixed(1)}`;
                activeStrokeRef.current = next;
                setActiveStroke(next);
              }}
              onPointerUp={() => {
                if (activeStrokeRef.current) {
                  const finished = activeStrokeRef.current;
                  setStrokes((prev) => [...prev, finished]);
                  activeStrokeRef.current = null;
                  setActiveStroke(null);
                  happyTriggerRef.current(0.8, true);
                }
              }}
            >
              <text x="40" y="76" fill="rgba(255,255,255,0.9)" fontSize="19">
                Release checklist
              </text>
              <text x="40" y="98" fill="rgba(255,255,255,0.4)" fontSize="11.5">
                Drag anywhere here to test drawing
              </text>
              <path
                d="M32 74 C28 40 98 34 156 38 C212 42 232 58 218 84 C202 110 90 112 50 100 C26 92 24 66 58 50"
                fill="none"
                stroke="#E0A32E"
                strokeWidth="3"
                strokeLinecap="round"
              />
              {strokes.map((pts, i) => (
                <polyline
                  key={i}
                  points={pts}
                  fill="none"
                  stroke="#E0A32E"
                  strokeWidth="3"
                  strokeLinecap="round"
                  strokeLinejoin="round"
                />
              ))}
              {activeStroke && (
                <polyline
                  points={activeStroke}
                  fill="none"
                  stroke="#E0A32E"
                  strokeWidth="3"
                  strokeLinecap="round"
                  strokeLinejoin="round"
                />
              )}
              <rect
                x="352"
                y="22"
                width="194"
                height="112"
                rx="10"
                fill="none"
                stroke="rgba(255,255,255,0.48)"
                strokeWidth="1"
                strokeDasharray="4 5"
              />
              <circle cx="370" cy="42" r="4" fill="#E5484D" />
              <text
                x="382"
                y="45.5"
                fill="rgba(255,255,255,0.62)"
                fontSize="10"
                fontFamily="monospace"
              >
                REC 00:04 · AUDIO ON
              </text>
            </svg>
          )}

          {step === 3 && (
            <div
              style={{
                width: "100%",
                maxWidth: 490,
                margin: "0 auto",
                display: "flex",
                flexDirection: "column",
                textAlign: "left",
              }}
            >
              {[
                {
                  title: "Open at startup",
                  detail: "Start Ochi automatically when Windows signs in",
                  on: settings?.launchAtLogin ?? false,
                  onClick: () => void handleToggleStartup(),
                },
                {
                  title: "Shortcuts & Windows OCR",
                  detail: "Global hotkeys, double-tap gestures, and local image OCR",
                  on: hookActive,
                  onClick: () => happyTriggerRef.current(0.7, true),
                },
                {
                  title: "Parakeet v3 speech model",
                  detail:
                    dictation?.phase === "downloadingModel"
                      ? "Downloading local speech model…"
                      : "Local voice dictation (~640 MB one-time download)",
                  on: dictation?.modelReady ?? false,
                  onClick: () => {
                    if (!dictation?.modelReady) void handleDownloadModel();
                    else happyTriggerRef.current(0.7, true);
                  },
                },
              ].map((row, i) => (
                <button
                  key={row.title}
                  onClick={row.onClick}
                  style={{
                    display: "grid",
                    gridTemplateColumns: "20px 1fr auto",
                    alignItems: "center",
                    height: 54,
                    width: "100%",
                    textAlign: "left",
                    background: "none",
                    border: "none",
                    borderBottom: i < 2 ? "1px solid rgba(255,255,255,0.08)" : "none",
                    color: "#fff",
                    cursor: "pointer",
                  }}
                >
                  <span
                    style={{
                      width: 6,
                      height: 6,
                      borderRadius: "50%",
                      background: row.on ? "#fff" : "rgba(255,255,255,0.22)",
                      boxShadow: row.on ? "0 0 12px #E0A32E" : "none",
                    }}
                  />
                  <span>
                    <b style={{ display: "block", fontSize: 13.5, fontWeight: 500 }}>{row.title}</b>
                    <span style={{ fontSize: 11.5, color: "rgba(255,255,255,0.4)" }}>
                      {row.detail}
                    </span>
                  </span>
                  <span
                    style={{
                      width: 38,
                      height: 22,
                      borderRadius: 999,
                      border: row.on
                        ? "1px solid rgba(255,214,140,0.7)"
                        : "1px solid rgba(255,255,255,0.2)",
                      background: row.on ? "rgba(224,163,46,0.32)" : "transparent",
                      boxShadow: row.on ? "0 0 18px rgba(224,163,46,0.45)" : "none",
                      padding: 3,
                      display: "flex",
                      justifyContent: row.on ? "flex-end" : "flex-start",
                      alignItems: "center",
                    }}
                  >
                    <span
                      style={{
                        width: 14,
                        height: 14,
                        borderRadius: "50%",
                        background: row.on ? "#fff" : "rgba(255,255,255,0.5)",
                      }}
                    />
                  </span>
                </button>
              ))}
            </div>
          )}
        </div>

        {/* Navigation footer */}
        <div
          style={{
            width: "100%",
            display: "flex",
            alignItems: "center",
            justifyContent: "space-between",
            paddingTop: 10,
          }}
        >
          <div style={{ width: 150, display: "flex", gap: 12 }}>
            {step > 0 && (
              <button
                onClick={() => go(step - 1)}
                style={{
                  background: "none",
                  border: "none",
                  color: "rgba(255,255,255,0.42)",
                  fontSize: 12.5,
                  cursor: "pointer",
                }}
              >
                Back
              </button>
            )}
            {step < 3 && (
              <button
                onClick={() => go(3)}
                style={{
                  background: "none",
                  border: "none",
                  color: "rgba(255,255,255,0.42)",
                  fontSize: 12.5,
                  cursor: "pointer",
                }}
              >
                Skip
              </button>
            )}
          </div>

          <div style={{ display: "flex", gap: 8, alignItems: "center" }}>
            {STEPS.map((s, i) => (
              <button
                key={s.id}
                aria-label={s.eyebrow}
                onClick={() => go(i)}
                style={{
                  width: i === step ? 24 : 7,
                  height: 7,
                  borderRadius: 99,
                  border: "none",
                  background: i === step ? "#fff" : "rgba(255,255,255,0.22)",
                  boxShadow: i === step ? "0 0 14px rgba(224,163,46,0.75)" : "none",
                  cursor: "pointer",
                  transition: "width 280ms ease",
                }}
              />
            ))}
          </div>

          <div style={{ width: 150, display: "flex", justifyContent: "flex-end" }}>
            <button
              onClick={() => {
                if (step === 3) void closeWelcomeWindow();
                else go(step + 1);
              }}
              style={{
                height: 34,
                padding: "0 18px",
                borderRadius: 999,
                fontSize: 12.5,
                fontWeight: 500,
                cursor: "pointer",
                background: step === 3 ? "#fff" : "transparent",
                color: step === 3 ? "#000" : "#fff",
                border: step === 3 ? "1px solid #fff" : "1px solid rgba(255,255,255,0.2)",
                boxShadow: step === 3 ? "0 0 24px rgba(224,163,46,0.48)" : "none",
              }}
            >
              {step === 3 ? "Start using Ochi" : "Continue"}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
