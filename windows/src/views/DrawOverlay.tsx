import { useEffect, useRef, useState } from "react";
import { ArrowUpRight, Circle, Pen, Redo2, Square, Trash2, Undo2, X } from "lucide-react";
import { closeDrawOverlay } from "../lib/tauri";

type Tool = "pen" | "arrow" | "rect" | "ellipse";

interface Point {
  x: number;
  y: number;
}

interface Stroke {
  tool: Tool;
  color: string;
  width: number;
  points: Point[];
}

const COLORS = ["#E5484D", "#E0A32E", "#3DA35D", "#6FB6EF", "#C98BE0", "#FFFFFF"];

export function DrawOverlay() {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [tool, setTool] = useState<Tool>("pen");
  const [color, setColor] = useState(COLORS[0]);
  const [width, setWidth] = useState(4);
  const [strokes, setStrokes] = useState<Stroke[]>([]);
  const [redoStack, setRedoStack] = useState<Stroke[]>([]);
  const activeStroke = useRef<Stroke | null>(null);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        void closeDrawOverlay();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "z") {
        e.preventDefault();
        if (e.shiftKey) {
          setRedoStack((r) => {
            if (r.length === 0) return r;
            const last = r[r.length - 1];
            setStrokes((s) => [...s, last]);
            return r.slice(0, -1);
          });
        } else {
          setStrokes((s) => {
            if (s.length === 0) return s;
            const last = s[s.length - 1];
            setRedoStack((r) => [...r, last]);
            return s.slice(0, -1);
          });
        }
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, []);

  const redraw = (list: Stroke[], draft?: Stroke | null) => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = window.devicePixelRatio || 1;
    if (canvas.width !== Math.floor(window.innerWidth * dpr) || canvas.height !== Math.floor(window.innerHeight * dpr)) {
      canvas.width = Math.floor(window.innerWidth * dpr);
      canvas.height = Math.floor(window.innerHeight * dpr);
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, window.innerWidth, window.innerHeight);

    for (const stroke of draft ? [...list, draft] : list) {
      drawStroke(ctx, stroke);
    }
  };

  useEffect(() => {
    redraw(strokes, activeStroke.current);
  }, [strokes]);

  const onPointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    e.currentTarget.setPointerCapture(e.pointerId);
    activeStroke.current = {
      tool,
      color,
      width,
      points: [{ x: e.clientX, y: e.clientY }],
    };
    redraw(strokes, activeStroke.current);
  };

  const onPointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    if (!activeStroke.current) return;
    const pt = { x: e.clientX, y: e.clientY };
    if (activeStroke.current.tool === "pen") {
      activeStroke.current.points.push(pt);
    } else if (activeStroke.current.points.length === 1) {
      activeStroke.current.points.push(pt);
    } else {
      activeStroke.current.points[1] = pt;
    }
    redraw(strokes, activeStroke.current);
  };

  const onPointerUp = () => {
    if (!activeStroke.current) return;
    const finished = activeStroke.current;
    activeStroke.current = null;
    setStrokes((s) => [...s, finished]);
    setRedoStack([]);
  };

  return (
    <div style={{ width: "100%", height: "100%", position: "relative" }}>
      <canvas
        ref={canvasRef}
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={onPointerUp}
        style={{ width: "100%", height: "100%", cursor: "crosshair", display: "block" }}
      />

      {/* Floating bottom toolbar */}
      <div
        className="ochi-card"
        style={{
          position: "fixed",
          bottom: 24,
          left: "50%",
          transform: "translateX(-50%)",
          padding: "8px 12px",
          display: "flex",
          alignItems: "center",
          gap: 8,
          boxShadow: "0 14px 40px rgba(0,0,0,0.65)",
        }}
      >
        {(
          [
            ["pen", Pen, "Freehand"],
            ["arrow", ArrowUpRight, "Arrow"],
            ["rect", Square, "Rectangle"],
            ["ellipse", Circle, "Ellipse"],
          ] as const
        ).map(([id, Icon, label]) => (
          <button
            key={id}
            title={label}
            className="ochi-chip"
            style={{
              padding: "6px 8px",
              background: tool === id ? "rgba(255,255,255,0.2)" : "transparent",
            }}
            onClick={() => setTool(id)}
          >
            <Icon size={14} />
          </button>
        ))}

        <div style={{ width: 1, height: 18, background: "var(--hairline-hover)" }} />

        {COLORS.map((c) => (
          <button
            key={c}
            onClick={() => setColor(c)}
            style={{
              width: 18,
              height: 18,
              borderRadius: "50%",
              background: c,
              border: color === c ? "2px solid #fff" : "1px solid rgba(255,255,255,0.25)",
              cursor: "pointer",
            }}
          />
        ))}

        <div style={{ width: 1, height: 18, background: "var(--hairline-hover)" }} />

        <input
          type="range"
          min={2}
          max={14}
          value={width}
          onChange={(e) => setWidth(Number(e.target.value))}
          style={{ width: 64 }}
        />

        <button
          className="ochi-chip"
          title="Undo (Ctrl+Z)"
          disabled={strokes.length === 0}
          style={{ opacity: strokes.length === 0 ? 0.4 : 1 }}
          onClick={() =>
            setStrokes((s) => {
              if (!s.length) return s;
              setRedoStack((r) => [...r, s[s.length - 1]]);
              return s.slice(0, -1);
            })
          }
        >
          <Undo2 size={14} />
        </button>
        <button
          className="ochi-chip"
          title="Redo (Ctrl+Shift+Z)"
          disabled={redoStack.length === 0}
          style={{ opacity: redoStack.length === 0 ? 0.4 : 1 }}
          onClick={() =>
            setRedoStack((r) => {
              if (!r.length) return r;
              setStrokes((s) => [...s, r[r.length - 1]]);
              return r.slice(0, -1);
            })
          }
        >
          <Redo2 size={14} />
        </button>
        <button
          className="ochi-chip"
          title="Clear"
          onClick={() => {
            setStrokes([]);
            setRedoStack([]);
          }}
        >
          <Trash2 size={14} />
        </button>
        <button
          className="ochi-chip destructive"
          title="Close (Esc)"
          onClick={() => void closeDrawOverlay()}
        >
          <X size={14} /> Esc
        </button>
      </div>
    </div>
  );
}

function drawStroke(ctx: CanvasRenderingContext2D, stroke: Stroke) {
  if (stroke.points.length === 0) return;
  ctx.save();
  ctx.strokeStyle = stroke.color;
  ctx.fillStyle = stroke.color;
  ctx.lineWidth = stroke.width;
  ctx.lineCap = "round";
  ctx.lineJoin = "round";

  const start = stroke.points[0];
  const end = stroke.points[stroke.points.length - 1];

  switch (stroke.tool) {
    case "pen": {
      ctx.beginPath();
      ctx.moveTo(start.x, start.y);
      for (let i = 1; i < stroke.points.length; i++) {
        ctx.lineTo(stroke.points[i].x, stroke.points[i].y);
      }
      ctx.stroke();
      break;
    }
    case "rect": {
      ctx.strokeRect(start.x, start.y, end.x - start.x, end.y - start.y);
      break;
    }
    case "ellipse": {
      const cx = (start.x + end.x) / 2;
      const cy = (start.y + end.y) / 2;
      const rx = Math.abs(end.x - start.x) / 2;
      const ry = Math.abs(end.y - start.y) / 2;
      ctx.beginPath();
      ctx.ellipse(cx, cy, rx, ry, 0, 0, Math.PI * 2);
      ctx.stroke();
      break;
    }
    case "arrow": {
      ctx.beginPath();
      ctx.moveTo(start.x, start.y);
      ctx.lineTo(end.x, end.y);
      ctx.stroke();
      const angle = Math.atan2(end.y - start.y, end.x - start.x);
      const head = Math.max(12, stroke.width * 3.2);
      ctx.beginPath();
      ctx.moveTo(end.x, end.y);
      ctx.lineTo(
        end.x - head * Math.cos(angle - Math.PI / 6),
        end.y - head * Math.sin(angle - Math.PI / 6),
      );
      ctx.lineTo(
        end.x - head * Math.cos(angle + Math.PI / 6),
        end.y - head * Math.sin(angle + Math.PI / 6),
      );
      ctx.closePath();
      ctx.fill();
      break;
    }
  }
  ctx.restore();
}
