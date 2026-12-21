import { useEffect, useState } from "react";
import { getSettings, onEvent } from "../lib/tauri";
import type { InputOverlayPosition, InputOverlaySnapshot } from "../types/ochi";

const POSITION_STYLES: Record<InputOverlayPosition, React.CSSProperties> = {
  topLeft: { top: 28, left: 28 },
  topRight: { top: 28, right: 28 },
  bottomLeft: { bottom: 32, left: 28 },
  bottomCenter: { bottom: 32, left: "50%", transform: "translateX(-50%)" },
  bottomRight: { bottom: 32, right: 28 },
};

export function InputOverlay() {
  const [snapshot, setSnapshot] = useState<InputOverlaySnapshot>({
    active: false,
    badges: [],
    ripples: [],
  });
  const [position, setPosition] = useState<InputOverlayPosition>("bottomCenter");

  useEffect(() => {
    void getSettings()
      .then((s) => setPosition(s.inputOverlay.position))
      .catch(() => {});

    let unlistenSnap: (() => void) | undefined;
    let unlistenSettings: (() => void) | undefined;

    onEvent<InputOverlaySnapshot>("ochi://input-overlay", (s) => setSnapshot(s)).then((fn) => {
      unlistenSnap = fn;
    });
    onEvent<{ inputOverlay: { position: InputOverlayPosition } }>(
      "ochi://settings-changed",
      (s) => setPosition(s.inputOverlay.position),
    ).then((fn) => {
      unlistenSettings = fn;
    });

    return () => {
      unlistenSnap?.();
      unlistenSettings?.();
    };
  }, []);

  if (!snapshot.active) return null;

  return (
    <div style={{ width: "100%", height: "100%", position: "relative", pointerEvents: "none" }}>
      {/* Click ripples */}
      {snapshot.ripples.map((r) => {
        const ringColor =
          r.button === "right" ? "#E0A32E" : r.button === "middle" ? "#6FB6EF" : "#FFFFFF";
        return (
          <div
            key={r.id}
            style={{
              position: "fixed",
              left: r.x,
              top: r.y,
              width: 34,
              height: 34,
              borderRadius: "50%",
              border: `2.5px solid ${ringColor}`,
              boxShadow: `0 0 12px ${ringColor}66`,
              animation: "ripple-out 520ms cubic-bezier(0.16, 1, 0.3, 1) forwards",
            }}
          />
        );
      })}

      {/* Keystroke trail HUD */}
      {snapshot.badges.length > 0 && (
        <div
          style={{
            position: "fixed",
            display: "flex",
            alignItems: "center",
            gap: 8,
            ...POSITION_STYLES[position],
          }}
        >
          {snapshot.badges.map((b, i) => {
            const isNewest = i === snapshot.badges.length - 1;
            return (
              <div
                key={b.id}
                style={{
                  padding: "7px 13px",
                  borderRadius: 11,
                  background: isNewest ? "rgba(13, 13, 15, 0.92)" : "rgba(13, 13, 15, 0.72)",
                  border: `1px solid ${isNewest ? "rgba(255,255,255,0.28)" : "rgba(255,255,255,0.12)"}`,
                  fontFamily: "var(--font-mono)",
                  fontSize: 14,
                  fontWeight: 600,
                  color: "var(--bone-white)",
                  boxShadow: "0 10px 28px rgba(0,0,0,0.5)",
                  display: "flex",
                  alignItems: "center",
                  gap: 6,
                }}
              >
                <span>{b.label}</span>
                {b.count > 1 && (
                  <span style={{ color: "var(--amber-pin)", fontSize: 12 }}>×{b.count}</span>
                )}
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
}
