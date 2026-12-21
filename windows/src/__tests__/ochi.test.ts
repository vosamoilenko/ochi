import { describe, expect, it } from "vitest";
import {
  formatBytes,
  formatDuration,
  formatRelativeTime,
  isLightHex,
  maskSecret,
  plainPastePreview,
} from "../lib/format";
import type { ClipRecord } from "../types/ochi";

describe("format utilities", () => {
  it("formats byte sizes cleanly", () => {
    expect(formatBytes(512)).toBe("512 B");
    expect(formatBytes(2048)).toBe("2.0 KB");
    expect(formatBytes(5 * 1024 * 1024)).toBe("5.0 MB");
  });

  it("formats durations as mm:ss", () => {
    expect(formatDuration(0)).toBe("00:00");
    expect(formatDuration(65)).toBe("01:05");
  });

  it("formats relative timestamps", () => {
    const now = 1_700_000_000_000;
    expect(formatRelativeTime(now - 5_000, now)).toBe("just now");
    expect(formatRelativeTime(now - 90_000, now)).toBe("1m ago");
    expect(formatRelativeTime(now - 7_200_000, now)).toBe("2h ago");
  });

  it("masks vaulted secrets and chooses contrast correctly", () => {
    expect(maskSecret("ghp_1234567890abcdef")).toBe("ghp_12••••••••cdef");
    expect(isLightHex("#FFFFFF")).toBe(true);
    expect(isLightHex("#0D0D0F")).toBe(false);
  });

  it("prefers OCR text for image plain-paste preview", () => {
    const imgClip: ClipRecord = {
      id: "1",
      kind: "image",
      text: "",
      ocrText: "Detected receipt total $12.50",
      blobPath: "C:\\Users\\demo\\shot.png",
      pinned: false,
      createdAt: 0,
      updatedAt: 0,
      contentHash: "abc",
    };
    expect(plainPastePreview(imgClip)).toBe("Detected receipt total $12.50");
  });
});
