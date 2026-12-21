import { useEffect, useRef, useState } from "react";
import { onEvent, setShelfOpen } from "../lib/tauri";
import type { EyesRenderState } from "../types/ochi";

const INITIAL_EYES: EyesRenderState = {
  visible: true,
  gazeX: 0,
  gazeY: 0,
  blink: 0,
  mood: "neutral",
  sleeping: false,
  headYaw: 0,
};

export function EyesIsland() {
  const [eyes, setEyes] = useState<EyesRenderState>(INITIAL_EYES);
  const hoverTimer = useRef<number | null>(null);

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    onEvent<EyesRenderState>("ochi://eyes-frame", (frame) => setEyes(frame)).then((fn) => {
      unlisten = fn;
    });
    return () => {
      unlisten?.();
      if (hoverTimer.current) window.clearTimeout(hoverTimer.current);
    };
  }, []);

  if (!eyes.visible) {
    return null;
  }

  const eyeHeight = Math.max(2.2, 13 * (1 - eyes.blink * 0.86));
  const leftWidth = 13.4 - eyes.headYaw * 3.2;
  const rightWidth = 13.4 + eyes.headYaw * 3.2;
  const offsetX = eyes.gazeX * 5.2;
  const offsetY = eyes.gazeY * 3.2;
  const isRecording = eyes.mood === "recording";

  const handleMouseEnter = () => {
    if (hoverTimer.current) window.clearTimeout(hoverTimer.current);
    hoverTimer.current = window.setTimeout(() => {
      void setShelfOpen(true);
    }, 180);
  };

  const handleMouseLeave = () => {
    if (hoverTimer.current) {
      window.clearTimeout(hoverTimer.current);
      hoverTimer.current = null;
    }
  };

  return (
    <div
      onMouseEnter={handleMouseEnter}
      onMouseLeave={handleMouseLeave}
      onClick={() => void setShelfOpen(true)}
      title="Hover or click to open Ochi clipboard shelf"
      style={{
        width: "100%",
        height: "100%",
        display: "flex",
        justifyContent: "center",
        alignItems: "flex-start",
        cursor: "pointer",
      }}
    >
      <div
        style={{
          width: 176,
          height: 32,
          background: "var(--notch-void)",
          borderBottomLeftRadius: 12,
          borderBottomRightRadius: 12,
          borderLeft: "1px solid rgba(255,255,255,0.08)",
          borderRight: "1px solid rgba(255,255,255,0.08)",
          borderBottom: "1px solid rgba(255,255,255,0.1)",
          display: "flex",
          alignItems: "center",
          justifyContent: "center",
          position: "relative",
          boxShadow: "0 6px 24px rgba(0,0,0,0.55)",
        }}
      >
        <svg width="86" height="24" viewBox="0 0 86 24" aria-label="Ochi eyes">
          {eyes.sleeping ? (
            <g stroke="#ffffff" strokeOpacity="0.65" strokeWidth="2.2" strokeLinecap="round" fill="none">
              <path d="M22 12 Q28 16.5 34 12" />
              <path d="M52 12 Q58 16.5 64 12" />
            </g>
          ) : (
            <g transform={`translate(${offsetX.toFixed(2)}, ${offsetY.toFixed(2)})`}>
              <rect
                x={27 - leftWidth / 2}
                y={12 - eyeHeight / 2}
                width={leftWidth}
                height={eyeHeight}
                rx={Math.min(5.2, eyeHeight / 2)}
                fill="#ffffff"
              />
              <rect
                x={59 - rightWidth / 2}
                y={12 - eyeHeight / 2}
                width={rightWidth}
                height={eyeHeight}
                rx={Math.min(5.2, eyeHeight / 2)}
                fill="#ffffff"
              />
            </g>
          )}
          {isRecording && <circle cx="76" cy="7" r="3.6" fill="#E5484D" />}
        </svg>
      </div>
    </div>
  );
}
