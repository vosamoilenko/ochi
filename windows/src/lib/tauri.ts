import { invoke, convertFileSrc } from "@tauri-apps/api/core";
import { listen, type UnlistenFn } from "@tauri-apps/api/event";
import type {
  AppSettings,
  CaptureRect,
  ClipKind,
  ClipRecord,
  DictationStatus,
  EyesRenderState,
  InputOverlaySnapshot,
  PickerIntent,
  RecordingStatus,
  StorageUsage,
} from "../types/ochi";

export function isTauriRuntime(): boolean {
  return typeof window !== "undefined" && "__TAURI_INTERNALS__" in window;
}

export function fileToAssetUrl(path: string): string {
  if (!isTauriRuntime()) return path;
  return convertFileSrc(path);
}

export async function listClips(params?: {
  query?: string;
  kind?: ClipKind | null;
  pinnedOnly?: boolean;
  limit?: number;
}): Promise<ClipRecord[]> {
  if (!isTauriRuntime()) return [];
  return invoke<ClipRecord[]>("list_clips", {
    query: params?.query ?? null,
    kind: params?.kind ?? null,
    pinnedOnly: params?.pinnedOnly ?? false,
    limit: params?.limit ?? 80,
  });
}

export async function pasteClip(id: string, plainOnly = false): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("paste_clip", { id, plainOnly });
}

export async function togglePinClip(id: string, pinned: boolean): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("set_clip_pinned", { id, pinned });
}

export async function updateClipText(id: string, text: string): Promise<ClipRecord | null> {
  if (!isTauriRuntime()) return null;
  return invoke<ClipRecord | null>("update_clip_text", { id, text });
}

export async function deleteClip(id: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("delete_clip", { id });
}

export async function getSettings(): Promise<AppSettings> {
  return invoke<AppSettings>("get_settings");
}

export async function saveSettings(settings: AppSettings): Promise<AppSettings> {
  return invoke<AppSettings>("save_settings", { settings });
}

export async function getStorageUsage(): Promise<StorageUsage> {
  return invoke<StorageUsage>("get_storage_usage");
}

export async function wipeStorage(): Promise<void> {
  await invoke("wipe_storage");
}

export async function eraseVault(): Promise<number> {
  return invoke<number>("erase_vault");
}

export async function listAudioInputDevices(): Promise<string[]> {
  if (!isTauriRuntime()) return [];
  return invoke<string[]>("list_audio_input_devices");
}

export async function setShelfOpen(open: boolean): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("set_shelf_open", { open });
}

export async function openSettingsWindow(tab?: string): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("open_settings_window", { tab: tab ?? "general" });
}

export async function openWelcomeWindow(): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("open_welcome_window");
}

export async function closeWelcomeWindow(): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("close_welcome_window");
}

export async function closeDrawOverlay(): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("close_draw_overlay");
}

export async function startRegionPicker(intent: PickerIntent): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("start_region_picker", { intent });
}

export async function completeRegionPick(
  intent: PickerIntent,
  rect: CaptureRect | null,
): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke("complete_region_pick", { intent, rect });
}

export async function getRecordingStatus(): Promise<RecordingStatus> {
  return invoke<RecordingStatus>("get_recording_status");
}

export async function stopRecording(): Promise<void> {
  await invoke("stop_recording");
}

export async function discardRecording(): Promise<void> {
  await invoke("discard_recording");
}

export async function getDictationStatus(): Promise<DictationStatus> {
  return invoke<DictationStatus>("get_dictation_status");
}

export async function toggleDictation(): Promise<void> {
  await invoke("toggle_dictation");
}

export async function cancelDictation(): Promise<void> {
  await invoke("cancel_dictation");
}

export async function downloadDictationModel(): Promise<void> {
  await invoke("download_dictation_model");
}

export async function getHookStatus(): Promise<{ active: boolean; hotkeysRegistered: number; conflict: string | null }> {
  if (!isTauriRuntime()) {
    return { active: true, hotkeysRegistered: 6, conflict: null };
  }
  return invoke("get_hook_status");
}

export function onEvent<T>(event: string, handler: (payload: T) => void): Promise<UnlistenFn> {
  if (!isTauriRuntime()) {
    return Promise.resolve(() => {});
  }
  return listen<T>(event, (e) => handler(e.payload));
}

export type { EyesRenderState, InputOverlaySnapshot };
