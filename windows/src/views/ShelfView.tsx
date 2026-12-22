import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Camera,
  Check,
  Code2,
  Copy,
  FileText,
  Image as ImageIcon,
  Link2,
  Mic,
  Palette,
  Pencil,
  Pin,
  Play,
  Search,
  Settings,
  Shield,
  Trash2,
  Video,
  X,
} from "lucide-react";
import {
  deleteClip,
  fileToAssetUrl,
  getSettings,
  listClips,
  onEvent,
  openSettingsWindow,
  pasteClip,
  setShelfOpen,
  startRegionPicker,
  toggleDictation,
  togglePinClip,
  updateClipText,
} from "../lib/tauri";
import { formatRelativeTime, isLightHex, maskSecret } from "../lib/format";
import type { AppSettings, ClipKind, ClipRecord } from "../types/ochi";

type FilterTab = "all" | "pinned" | "image" | "code" | "link" | "color";

const FILTER_TABS: { id: FilterTab; label: string }[] = [
  { id: "all", label: "All" },
  { id: "pinned", label: "Pinned" },
  { id: "image", label: "Images" },
  { id: "code", label: "Code" },
  { id: "link", label: "Links" },
  { id: "color", label: "Colors" },
];

export function ShelfView() {
  const [clips, setClips] = useState<ClipRecord[]>([]);
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState<FilterTab>("all");
  const [selectedIdx, setSelectedIdx] = useState(0);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editDraft, setEditDraft] = useState("");
  const [appearance, setAppearance] = useState<
    Pick<
      AppSettings,
      | "shelfCardScale"
      | "shelfFrameStyle"
      | "shelfImageFit"
      | "shelfCodeTheme"
      | "glassMaterial"
      | "glassTint"
      | "glassCornerRadius"
    >
  >({
    shelfCardScale: 0.72,
    shelfFrameStyle: "print",
    shelfImageFit: "crop",
    shelfCodeTheme: "muted",
    glassMaterial: "clear",
    glassTint: "none",
    glassCornerRadius: 22,
  });
  const searchRef = useRef<HTMLInputElement>(null);
  const shelfRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    const applySettings = (s: AppSettings) =>
      setAppearance({
        shelfCardScale: s.shelfCardScale ?? 0.72,
        shelfFrameStyle: s.shelfFrameStyle ?? "print",
        shelfImageFit: s.shelfImageFit ?? "crop",
        shelfCodeTheme: s.shelfCodeTheme ?? "muted",
        glassMaterial: s.glassMaterial ?? "clear",
        glassTint: s.glassTint ?? "none",
        glassCornerRadius: s.glassCornerRadius ?? 22,
      });
    getSettings()
      .then(applySettings)
      .catch(() => {});
    onEvent<AppSettings>("ochi://settings-changed", applySettings).then((fn) => {
      unlisten = fn;
    });
    return () => unlisten?.();
  }, []);

  const loadClips = useCallback(async () => {
    const kind: ClipKind | null =
      filter === "all" || filter === "pinned" ? null : (filter as ClipKind);
    const pinnedOnly = filter === "pinned";
    const items = await listClips({ query, kind, pinnedOnly, limit: 80 });
    setClips(items);
    setSelectedIdx((idx) => Math.min(idx, Math.max(0, items.length - 1)));
  }, [query, filter]);

  useEffect(() => {
    void loadClips();
  }, [loadClips]);

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    onEvent("ochi://clips-changed", () => {
      void loadClips();
    }).then((fn) => {
      unlisten = fn;
    });
    return () => unlisten?.();
  }, [loadClips]);

  const selectedClip = useMemo(() => clips[selectedIdx] ?? null, [clips, selectedIdx]);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (editingId) {
        if (e.key === "Escape") {
          setEditingId(null);
        }
        return;
      }
      if (e.key === "Escape") {
        void setShelfOpen(false);
      } else if (e.key === "ArrowRight") {
        e.preventDefault();
        setSelectedIdx((i) => Math.min(clips.length - 1, i + 1));
      } else if (e.key === "ArrowLeft") {
        e.preventDefault();
        setSelectedIdx((i) => Math.max(0, i - 1));
      } else if (e.key === "Enter" && selectedClip) {
        e.preventDefault();
        void pasteClip(selectedClip.id, e.shiftKey);
      } else if (e.key === "/" && document.activeElement !== searchRef.current) {
        e.preventDefault();
        searchRef.current?.focus();
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [clips.length, editingId, selectedClip]);

  const handleSaveEdit = async (id: string) => {
    await updateClipText(id, editDraft);
    setEditingId(null);
    await loadClips();
  };

  const glassBackground = (() => {
    const tint =
      appearance.glassMaterial === "off"
        ? "transparent"
        : appearance.glassTint === "amber"
          ? "rgba(224, 163, 46, 0.14)"
          : appearance.glassTint === "white"
            ? "rgba(255, 255, 255, 0.10)"
            : "transparent";
    const base =
      appearance.glassMaterial === "off"
        ? "rgba(13, 13, 15, 0.99)"
        : appearance.glassMaterial === "regular"
          ? "rgba(18, 18, 22, 0.90)"
          : "rgba(13, 13, 17, 0.76)";
    return tint === "transparent" ? base : `linear-gradient(${tint}, ${tint}), ${base}`;
  })();

  const cardWidth = Math.round(244 * (appearance.shelfCardScale / 0.72));
  const shelfRadius = Math.max(0, Math.min(40, appearance.glassCornerRadius));

  return (
    <div
      style={{
        width: "100%",
        height: "100%",
        background: glassBackground,
        backdropFilter:
          appearance.glassMaterial === "off"
            ? "none"
            : appearance.glassMaterial === "regular"
              ? "blur(22px)"
              : "blur(10px)",
        borderBottomLeftRadius: shelfRadius,
        borderBottomRightRadius: shelfRadius,
        borderLeft: "1px solid var(--hairline)",
        borderRight: "1px solid var(--hairline)",
        borderBottom: "1px solid var(--hairline-hover)",
        display: "flex",
        flexDirection: "column",
        padding: "12px 16px 14px",
        gap: 10,
        boxShadow: "0 20px 56px rgba(0, 0, 0, 0.72)",
      }}
    >
      {/* Top toolbar */}
      <div style={{ display: "flex", alignItems: "center", gap: 10 }}>
        <div
          style={{
            display: "flex",
            alignItems: "center",
            gap: 8,
            flex: 1,
            maxWidth: 320,
            padding: "6px 10px",
            borderRadius: 10,
            background: "var(--slate-lift)",
            border: "1px solid var(--hairline)",
          }}
        >
          <Search size={14} color="rgba(255,255,255,0.48)" />
          <input
            ref={searchRef}
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder="Search clips, OCR text, apps…"
            style={{
              background: "transparent",
              border: "none",
              outline: "none",
              fontSize: 13,
              width: "100%",
            }}
          />
          {query && (
            <button
              onClick={() => setQuery("")}
              style={{ background: "none", border: "none", cursor: "pointer", display: "flex" }}
            >
              <X size={13} color="rgba(255,255,255,0.5)" />
            </button>
          )}
        </div>

        <div style={{ display: "flex", gap: 4 }}>
          {FILTER_TABS.map((t) => {
            const active = filter === t.id;
            return (
              <button
                key={t.id}
                onClick={() => setFilter(t.id)}
                className="ochi-chip"
                style={{
                  padding: "4px 10px",
                  background: active ? "rgba(255,255,255,0.16)" : "transparent",
                  borderColor: active ? "var(--hairline-hover)" : "transparent",
                  color: active ? "var(--bone-white)" : "var(--ash-mid)",
                }}
              >
                {t.label}
              </button>
            );
          })}
        </div>

        <div style={{ marginLeft: "auto", display: "flex", alignItems: "center", gap: 6 }}>
          <button
            className="ochi-chip"
            title="Screenshot (Ctrl+Alt+Shift+4)"
            onClick={() => void startRegionPicker("screenshot")}
          >
            <Camera size={13} />
          </button>
          <button
            className="ochi-chip"
            title="Record Screen (Ctrl+Alt+Shift+5)"
            onClick={() => void startRegionPicker("record")}
          >
            <Video size={13} />
          </button>
          <button
            className="ochi-chip"
            title="Voice Dictation (Ctrl×2)"
            onClick={() => void toggleDictation()}
          >
            <Mic size={13} />
          </button>
          <button
            className="ochi-chip"
            title="Settings"
            onClick={() => void openSettingsWindow("general")}
          >
            <Settings size={13} />
          </button>
          <button
            className="ochi-chip"
            title="Close (Esc)"
            onClick={() => void setShelfOpen(false)}
          >
            <X size={13} />
          </button>
        </div>
      </div>

      {/* Horizontal shelf of clip cards */}
      <div
        ref={shelfRef}
        onWheel={(e) => {
          const el = shelfRef.current;
          if (!el) return;
          if (Math.abs(e.deltaY) > Math.abs(e.deltaX) && e.deltaY !== 0) {
            el.scrollLeft += e.deltaY;
            e.preventDefault();
          }
        }}
        style={{
          display: "flex",
          gap: 12,
          overflowX: "auto",
          overflowY: "hidden",
          flex: 1,
          paddingBottom: 4,
          alignItems: "stretch",
        }}
      >
        {clips.length === 0 ? (
          <div
            style={{
              flex: 1,
              display: "flex",
              alignItems: "center",
              justifyContent: "center",
              color: "var(--fog-low)",
              fontSize: 13,
            }}
          >
            {query ? "No clips match your search." : "Copy text, links, colors, code, or screenshots — they appear here."}
          </div>
        ) : (
          clips.map((clip, idx) => {
            const isSelected = idx === selectedIdx;
            const isEditing = editingId === clip.id;
            const itemWidth =
              clip.kind === "image" && appearance.shelfImageFit === "aspect"
                ? Math.round(cardWidth * 1.15)
                : cardWidth;
            const frameBorder =
              appearance.shelfFrameStyle === "none" ? undefined : "3px solid #faf8f3";
            const frameBottom =
              appearance.shelfFrameStyle === "print"
                ? "10px solid #faf8f3"
                : appearance.shelfFrameStyle === "even"
                  ? "3px solid #faf8f3"
                  : undefined;
            return (
              <div
                key={clip.id}
                className="ochi-card"
                onClick={() => setSelectedIdx(idx)}
                onDoubleClick={() => void pasteClip(clip.id, false)}
                style={{
                  width: itemWidth,
                  minWidth: itemWidth,
                  display: "flex",
                  flexDirection: "column",
                  overflow: "hidden",
                  border: frameBorder,
                  borderBottom: frameBottom,
                  borderColor:
                    appearance.shelfFrameStyle === "none" && isSelected
                      ? "rgba(255,255,255,0.42)"
                      : undefined,
                  boxShadow: isSelected ? "0 0 0 2px rgba(224,163,46,0.55)" : undefined,
                  cursor: "pointer",
                }}
              >
                {/* Card header */}
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    gap: 6,
                    padding: "8px 10px 6px",
                    borderBottom: "1px solid var(--hairline)",
                    fontSize: 11,
                    color: "var(--ash-mid)",
                  }}
                >
                  <KindIcon kind={clip.kind} />
                  <span style={{ textTransform: "capitalize", fontWeight: 600 }}>
                    {clip.language ?? clip.kind}
                  </span>
                  <span style={{ color: "var(--fog-low)" }}>· {formatRelativeTime(clip.updatedAt)}</span>
                  <div style={{ marginLeft: "auto", display: "flex", gap: 4 }}>
                    <button
                      title={clip.pinned ? "Unpin" : "Pin"}
                      onClick={(e) => {
                        e.stopPropagation();
                        void togglePinClip(clip.id, !clip.pinned).then(loadClips);
                      }}
                      style={{ background: "none", border: "none", cursor: "pointer", padding: 2 }}
                    >
                      <Pin
                        size={12}
                        color={clip.pinned ? "#E0A32E" : "rgba(255,255,255,0.42)"}
                        fill={clip.pinned ? "#E0A32E" : "none"}
                      />
                    </button>
                    {clip.kind !== "image" && clip.kind !== "secret" && (
                      <button
                        title="Edit text"
                        onClick={(e) => {
                          e.stopPropagation();
                          setEditingId(clip.id);
                          setEditDraft(clip.text);
                        }}
                        style={{ background: "none", border: "none", cursor: "pointer", padding: 2 }}
                      >
                        <Pencil size={12} color="rgba(255,255,255,0.42)" />
                      </button>
                    )}
                    <button
                      title="Delete"
                      onClick={(e) => {
                        e.stopPropagation();
                        void deleteClip(clip.id).then(loadClips);
                      }}
                      style={{ background: "none", border: "none", cursor: "pointer", padding: 2 }}
                    >
                      <Trash2 size={12} color="rgba(229,72,77,0.75)" />
                    </button>
                  </div>
                </div>

                {/* Card body */}
                <div style={{ flex: 1, padding: 10, overflow: "hidden", position: "relative" }}>
                  {isEditing ? (
                    <div style={{ display: "flex", flexDirection: "column", height: "100%", gap: 6 }}>
                      <textarea
                        autoFocus
                        value={editDraft}
                        onChange={(e) => setEditDraft(e.target.value)}
                        style={{
                          flex: 1,
                          resize: "none",
                          background: "var(--slate-sink)",
                          border: "1px solid var(--hairline-hover)",
                          borderRadius: 8,
                          padding: 6,
                          fontSize: 12,
                          outline: "none",
                        }}
                      />
                      <div style={{ display: "flex", justifyContent: "flex-end", gap: 6 }}>
                        <button className="ochi-chip" onClick={() => setEditingId(null)}>
                          Cancel
                        </button>
                        <button
                          className="ochi-chip primary"
                          onClick={() => void handleSaveEdit(clip.id)}
                        >
                          <Check size={12} /> Save
                        </button>
                      </div>
                    </div>
                  ) : (
                    <ClipCardBody
                      clip={clip}
                      imageFit={appearance.shelfImageFit}
                      codeTheme={appearance.shelfCodeTheme}
                    />
                  )}
                </div>

                {/* Card footer actions */}
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    padding: "6px 10px",
                    borderTop: "1px solid var(--hairline)",
                    background: "rgba(0,0,0,0.22)",
                    fontSize: 11,
                  }}
                >
                  <span
                    style={{
                      color: "var(--fog-low)",
                      maxWidth: 110,
                      overflow: "hidden",
                      textOverflow: "ellipsis",
                      whiteSpace: "nowrap",
                    }}
                  >
                    {clip.sourceApp ?? "Clipboard"}
                  </span>
                  <div style={{ display: "flex", gap: 6 }}>
                    {clip.kind === "image" && clip.ocrText && (
                      <button
                        className="ochi-chip"
                        style={{ padding: "2px 7px", fontSize: 11 }}
                        onClick={(e) => {
                          e.stopPropagation();
                          void pasteClip(clip.id, true);
                        }}
                      >
                        OCR Text
                      </button>
                    )}
                    <button
                      className="ochi-chip primary"
                      style={{ padding: "2px 8px", fontSize: 11 }}
                      onClick={(e) => {
                        e.stopPropagation();
                        void pasteClip(clip.id, false);
                      }}
                    >
                      <Copy size={11} /> Paste
                    </button>
                  </div>
                </div>
              </div>
            );
          })
        )}
      </div>
    </div>
  );
}

function KindIcon({ kind }: { kind: ClipKind }) {
  switch (kind) {
    case "link":
      return <Link2 size={12} color="#6FB6EF" />;
    case "code":
      return <Code2 size={12} color="#C98BE0" />;
    case "color":
    case "gradient":
      return <Palette size={12} color="#E0A32E" />;
    case "image":
      return <ImageIcon size={12} color="#9CCC7F" />;
    case "secret":
      return <Shield size={12} color="#E5484D" />;
    default:
      return <FileText size={12} color="rgba(255,255,255,0.62)" />;
  }
}

function ClipCardBody({
  clip,
  imageFit,
  codeTheme,
}: {
  clip: ClipRecord;
  imageFit: AppSettings["shelfImageFit"];
  codeTheme: AppSettings["shelfCodeTheme"];
}) {
  if (clip.kind === "color" && clip.colorHex) {
    const fg = isLightHex(clip.colorHex) ? "#0D0D0F" : "#FFFFFF";
    return (
      <div
        style={{
          height: "100%",
          borderRadius: 10,
          background: clip.colorHex,
          color: fg,
          display: "flex",
          flexDirection: "column",
          justifyContent: "flex-end",
          padding: 10,
          fontFamily: "var(--font-mono)",
          fontWeight: 600,
          fontSize: 14,
        }}
      >
        <span>{clip.colorHex}</span>
        <span style={{ fontSize: 11, opacity: 0.78 }}>{clip.text}</span>
      </div>
    );
  }

  if (clip.kind === "gradient") {
    return (
      <div
        style={{
          height: "100%",
          borderRadius: 10,
          background: clip.text,
          display: "flex",
          alignItems: "flex-end",
          padding: 8,
        }}
      >
        <span
          style={{
            background: "rgba(0,0,0,0.62)",
            padding: "3px 6px",
            borderRadius: 6,
            fontSize: 10,
            fontFamily: "var(--font-mono)",
            overflow: "hidden",
            textOverflow: "ellipsis",
            whiteSpace: "nowrap",
            width: "100%",
          }}
        >
          {clip.text}
        </span>
      </div>
    );
  }

  if (clip.kind === "file" && clip.blobPath) {
    return (
      <div style={{ height: "100%", position: "relative" }} title={clip.text}>
        <img
          src={fileToAssetUrl(clip.blobPath)}
          alt="Screen recording"
          style={{
            width: "100%",
            height: "100%",
            objectFit: imageFit === "fit" ? "contain" : "cover",
            borderRadius: 8,
            background: "#000",
          }}
        />
        <div style={{ position: "absolute", inset: 0, display: "grid", placeItems: "center" }}>
          <div
            style={{
              display: "grid",
              placeItems: "center",
              width: 32,
              height: 32,
              borderRadius: "50%",
              background: "rgba(0,0,0,0.45)",
            }}
          >
            <Play size={14} color="#fff" fill="#fff" />
          </div>
        </div>
      </div>
    );
  }

  if (clip.kind === "image" && clip.blobPath) {
    return (
      <div style={{ height: "100%", display: "flex", flexDirection: "column", gap: 6 }}>
        <img
          src={fileToAssetUrl(clip.blobPath)}
          alt="Copied screenshot"
          style={{
            width: "100%",
            height: clip.ocrText ? "70%" : "100%",
            objectFit: imageFit === "fit" ? "contain" : "cover",
            borderRadius: 8,
            background: "#000",
          }}
        />
        {clip.ocrText && (
          <div
            style={{
              fontSize: 11,
              color: "var(--ash-mid)",
              overflow: "hidden",
              display: "-webkit-box",
              WebkitLineClamp: 2,
              WebkitBoxOrient: "vertical",
            }}
          >
            {clip.ocrText}
          </div>
        )}
      </div>
    );
  }

  if (clip.kind === "secret") {
    return (
      <div
        style={{
          height: "100%",
          display: "flex",
          flexDirection: "column",
          justifyContent: "center",
          gap: 6,
          padding: 8,
          borderRadius: 10,
          background: "rgba(229, 72, 77, 0.08)",
          border: "1px solid rgba(229, 72, 77, 0.25)",
        }}
      >
        <div style={{ fontSize: 11, fontWeight: 600, color: "var(--error)" }}>Vaulted Secret</div>
        <div style={{ fontFamily: "var(--font-mono)", fontSize: 12, color: "var(--ash-mid)" }}>
          {maskSecret(clip.text)}
        </div>
      </div>
    );
  }

  if (clip.kind === "code") {
    const codeColor =
      codeTheme === "vivid"
        ? "#FF97DE"
        : codeTheme === "mono"
          ? "#F6F6F7"
          : "var(--syntax-entity)";
    return (
      <pre
        style={{
          fontFamily: "var(--font-mono)",
          fontSize: 11.5,
          lineHeight: 1.45,
          color: codeColor,
          whiteSpace: "pre-wrap",
          wordBreak: "break-word",
          margin: 0,
        }}
      >
        {clip.text.slice(0, 320)}
      </pre>
    );
  }

  return (
    <div
      style={{
        fontSize: 12.5,
        lineHeight: 1.45,
        color: clip.kind === "link" ? "#6FB6EF" : "var(--bone-white)",
        wordBreak: "break-word",
        overflow: "hidden",
        display: "-webkit-box",
        WebkitLineClamp: 6,
        WebkitBoxOrient: "vertical",
      }}
    >
      {clip.text}
    </div>
  );
}
