import { useEffect, useState } from "react";
import { completeRegionPick, onEvent } from "../lib/tauri";
import type { CaptureRect, PickerIntent } from "../types/ochi";

export function RegionPicker() {
  const params = new URLSearchParams(window.location.search);
  const [intent, setIntent] = useState<PickerIntent>(
    (params.get("intent") as PickerIntent) ?? "screenshot",
  );
  const [origin, setOrigin] = useState<{ x: number; y: number } | null>(null);
  const [current, setCurrent] = useState<{ x: number; y: number } | null>(null);

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    onEvent<PickerIntent>("ochi://picker-intent", (next) => {
      setIntent(next);
      setOrigin(null);
      setCurrent(null);
    }).then((fn) => {
      unlisten = fn;
    });

    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        void completeRegionPick(intent, null);
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => {
      unlisten?.();
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [intent]);

  const rect: CaptureRect | null =
    origin && current
      ? {
          x: Math.round(Math.min(origin.x, current.x)),
          y: Math.round(Math.min(origin.y, current.y)),
          width: Math.round(Math.abs(current.x - origin.x)),
          height: Math.round(Math.abs(current.y - origin.y)),
        }
      : null;

  const commit = (r: CaptureRect | null) => {
    setOrigin(null);
    setCurrent(null);
    void completeRegionPick(intent, r);
  };

  const label =
    intent === "record"
      ? "Drag a region to record, or click for full screen"
      : intent === "ocr"
        ? "Drag over text to recognize (Windows OCR)"
        : "Drag a region to screenshot, or click for full screen";

  return (
    <div
      onMouseDown={(e) => {
        if (e.button === 2) {
          commit(null);
          return;
        }
        setOrigin({ x: e.clientX, y: e.clientY });
        setCurrent({ x: e.clientX, y: e.clientY });
      }}
      onMouseMove={(e) => {
        if (origin) setCurrent({ x: e.clientX, y: e.clientY });
      }}
      onMouseUp={() => {
        if (!rect || rect.width < 8 || rect.height < 8) {
          // Single click = full primary display
          commit({
            x: 0,
            y: 0,
            width: Math.round(window.innerWidth),
            height: Math.round(window.innerHeight),
          });
        } else {
          commit(rect);
        }
      }}
      onContextMenu={(e) => {
        e.preventDefault();
        commit(null);
      }}
      style={{
        width: "100%",
        height: "100%",
        background: "rgba(0, 0, 0, 0.34)",
        cursor: "crosshair",
        position: "relative",
      }}
    >
      {/* Hint pill */}
      <div
        className="ochi-card"
        style={{
          position: "fixed",
          top: 24,
          left: "50%",
          transform: "translateX(-50%)",
          padding: "7px 14px",
          fontSize: 12.5,
          color: "var(--bone-white)",
          pointerEvents: "none",
        }}
      >
        {label} · <span style={{ color: "var(--fog-low)" }}>Esc to cancel</span>
      </div>

      {/* Live drag box */}
      {rect && rect.width > 4 && rect.height > 4 && (
        <div
          style={{
            position: "fixed",
            left: rect.x,
            top: rect.y,
            width: rect.width,
            height: rect.height,
            border: "1.5px solid #ffffff",
            background: "rgba(255, 255, 255, 0.08)",
            boxShadow: "0 0 0 9999px rgba(0, 0, 0, 0.28)",
            pointerEvents: "none",
          }}
        >
          <div
            style={{
              position: "absolute",
              bottom: -26,
              right: 0,
              padding: "2px 8px",
              borderRadius: 6,
              background: "rgba(13, 13, 15, 0.9)",
              fontFamily: "var(--font-mono)",
              fontSize: 11,
            }}
          >
            {rect.width} × {rect.height}
          </div>
        </div>
      )}
    </div>
  );
}
