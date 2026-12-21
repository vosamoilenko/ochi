import { useEffect, useState } from "react";
import { Square, Trash2, X } from "lucide-react";
import {
  cancelDictation,
  discardRecording,
  getDictationStatus,
  getRecordingStatus,
  onEvent,
  stopRecording,
  toggleDictation,
} from "../lib/tauri";
import { formatDuration } from "../lib/format";
import type { DictationStatus, RecordingStatus } from "../types/ochi";

export function DictationPill() {
  const [dictation, setDictation] = useState<DictationStatus | null>(null);
  const [recording, setRecording] = useState<RecordingStatus | null>(null);
  const [hovered, setHovered] = useState(false);

  useEffect(() => {
    void getDictationStatus().then(setDictation).catch(() => {});
    void getRecordingStatus().then(setRecording).catch(() => {});

    let unDict: (() => void) | undefined;
    let unRec: (() => void) | undefined;

    onEvent<DictationStatus>("ochi://dictation-status", setDictation).then((fn) => {
      unDict = fn;
    });
    onEvent<RecordingStatus>("ochi://recording-status", setRecording).then((fn) => {
      unRec = fn;
    });

    return () => {
      unDict?.();
      unRec?.();
    };
  }, []);

  const isRecActive = recording && (recording.phase === "live" || recording.phase === "paused");
  const isDictActive =
    dictation &&
    (dictation.phase === "recording" ||
      dictation.phase === "transcribing" ||
      dictation.phase === "downloadingModel");

  if (!isRecActive && !isDictActive) {
    return null;
  }

  return (
    <div
      style={{
        width: "100%",
        height: "100%",
        display: "flex",
        justifyContent: "center",
        alignItems: "flex-start",
      }}
    >
      <div
        onMouseEnter={() => setHovered(true)}
        onMouseLeave={() => setHovered(false)}
        style={{
          minWidth: 248,
          maxWidth: 420,
          height: 36,
          padding: "0 14px",
          background: "var(--notch-void)",
          borderBottomLeftRadius: 14,
          borderBottomRightRadius: 14,
          border: "1px solid var(--hairline-hover)",
          borderTop: "none",
          display: "flex",
          alignItems: "center",
          gap: 10,
          boxShadow: "0 10px 30px rgba(0,0,0,0.65)",
        }}
      >
        {isRecActive && recording ? (
          <>
            <span
              style={{
                width: 8,
                height: 8,
                borderRadius: "50%",
                background: "var(--error)",
              }}
            />
            <span style={{ fontFamily: "var(--font-mono)", fontSize: 12, fontWeight: 600 }}>
              {formatDuration(recording.elapsedSecs)}
            </span>
            <span style={{ fontSize: 11, color: "var(--fog-low)" }}>
              {recording.outputHeight}p
            </span>
            <div style={{ marginLeft: "auto", display: "flex", gap: 6 }}>
              {hovered && (
                <button
                  className="ochi-chip destructive"
                  style={{ padding: "2px 7px", fontSize: 11 }}
                  onClick={() => void discardRecording()}
                  title="Discard recording"
                >
                  <Trash2 size={11} />
                </button>
              )}
              <button
                className="ochi-chip primary"
                style={{ padding: "2px 8px", fontSize: 11 }}
                onClick={() => void stopRecording()}
              >
                <Square size={10} fill="currentColor" /> Stop
              </button>
            </div>
          </>
        ) : (
          dictation && (
            <>
              {/* Animated voice trace bar */}
              <div style={{ display: "flex", alignItems: "center", gap: 2, height: 16 }}>
                {[0.5, 0.9, 1.0, 0.75, 0.45].map((scale, i) => {
                  const h =
                    dictation.phase === "recording"
                      ? Math.max(3, Math.min(16, 4 + dictation.rmsLevel * 42 * scale))
                      : 3;
                  return (
                    <span
                      key={i}
                      style={{
                        width: 2.5,
                        height: h,
                        borderRadius: 2,
                        background:
                          dictation.phase === "transcribing"
                            ? "rgba(255,255,255,0.4)"
                            : "#ffffff",
                        transition: "height 60ms linear",
                      }}
                    />
                  );
                })}
              </div>
              {dictation.phase === "recording" && (
                <span
                  style={{
                    width: 7,
                    height: 7,
                    borderRadius: "50%",
                    background: "var(--error)",
                    flexShrink: 0,
                  }}
                />
              )}
              <span
                style={{
                  fontSize: 12,
                  color: "var(--bone-white)",
                  overflow: "hidden",
                  textOverflow: "ellipsis",
                  whiteSpace: "nowrap",
                  flex: 1,
                }}
              >
                {dictation.phase === "downloadingModel"
                  ? "Downloading Parakeet v3…"
                  : dictation.phase === "transcribing"
                    ? "Transcribing locally…"
                    : dictation.liveText || "Listening… (Ctrl×2 to paste)"}
              </span>
              <button
                className="ochi-chip"
                style={{ padding: "2px 6px" }}
                onClick={() => void toggleDictation()}
                title="Stop and paste"
              >
                <Square size={10} />
              </button>
              <button
                className="ochi-chip"
                style={{ padding: "2px 6px" }}
                onClick={() => void cancelDictation()}
                title="Cancel"
              >
                <X size={11} />
              </button>
            </>
          )
        )}
      </div>
    </div>
  );
}
