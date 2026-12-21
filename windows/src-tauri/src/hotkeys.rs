use crate::AppState;
use ochi_core::gestures::GestureAction;
use std::sync::Arc;
use tauri::AppHandle;

pub const HOTKEY_TOGGLE_SHELF: i32 = 1;
pub const HOTKEY_PASTE_PLAIN: i32 = 2;
pub const HOTKEY_SCREENSHOT: i32 = 4;
pub const HOTKEY_RECORD_REGION: i32 = 5;
pub const HOTKEY_COPY_OCR: i32 = 7;
pub const HOTKEY_REPEAT_SCREENSHOT: i32 = 8;

pub fn start_global_input_thread(app: AppHandle, state: Arc<AppState>) {
    #[cfg(windows)]
    {
        std::thread::Builder::new()
            .name("ochi-win32-input".into())
            .spawn(move || run_win32_input_loop(app, state))
            .ok();
    }
    #[cfg(not(windows))]
    {
        let _ = (app, state);
    }
}

#[cfg(windows)]
fn run_win32_input_loop(app: AppHandle, state: Arc<AppState>) {
    use ochi_core::gestures::ModifierFlags;
    use ochi_core::input_overlay::MouseButtonKind;
    use std::sync::atomic::Ordering;
    use std::sync::OnceLock;
    use std::time::Instant;
    use tauri::Emitter;
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::RemoteDesktop::{
        WTSRegisterSessionNotification, WTSUnRegisterSessionNotification, NOTIFY_FOR_THIS_SESSION,
    };
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        GetAsyncKeyState, RegisterHotKey, UnregisterHotKey, HOT_KEY_MODIFIERS, MOD_ALT,
        MOD_CONTROL, MOD_NOREPEAT, MOD_SHIFT, VK_CONTROL, VK_LCONTROL, VK_LMENU, VK_LSHIFT,
        VK_LWIN, VK_MENU, VK_RCONTROL, VK_RMENU, VK_RSHIFT, VK_RWIN, VK_SHIFT,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        CallNextHookEx, CreateWindowExW, DefWindowProcW, DispatchMessageW, GetMessageW,
        RegisterClassW, SetWindowsHookExW, TranslateMessage, UnhookWindowsHookEx, HHOOK,
        HWND_MESSAGE, KBDLLHOOKSTRUCT, MSLLHOOKSTRUCT, MSG, PBT_APMRESUMEAUTOMATIC,
        PBT_APMRESUMESUSPEND, WH_KEYBOARD_LL, WH_MOUSE_LL, WM_HOTKEY, WM_KEYDOWN, WM_KEYUP,
        WM_LBUTTONDOWN, WM_MBUTTONDOWN, WM_POWERBROADCAST, WM_RBUTTONDOWN, WM_SYSKEYDOWN,
        WM_SYSKEYUP, WM_WTSSESSION_CHANGE, WNDCLASSW, WTS_SESSION_UNLOCK,
    };

    struct HookCtx {
        app: AppHandle,
        state: Arc<AppState>,
        start: Instant,
    }

    static CTX: OnceLock<HookCtx> = OnceLock::new();
    let _ = CTX.set(HookCtx {
        app: app.clone(),
        state: Arc::clone(&state),
        start: Instant::now(),
    });

    fn current_modifiers() -> ModifierFlags {
        unsafe {
            let down = |vk: u16| (GetAsyncKeyState(vk as i32) as u16 & 0x8000) != 0;
            ModifierFlags {
                ctrl: down(VK_CONTROL.0) || down(VK_LCONTROL.0) || down(VK_RCONTROL.0),
                shift: down(VK_SHIFT.0) || down(VK_LSHIFT.0) || down(VK_RSHIFT.0),
                alt: down(VK_MENU.0) || down(VK_LMENU.0) || down(VK_RMENU.0),
                meta: down(VK_LWIN.0) || down(VK_RWIN.0),
            }
        }
    }

    fn is_modifier_vk(vk: u32) -> bool {
        matches!(
            vk as u16,
            x if x == VK_CONTROL.0
                || x == VK_LCONTROL.0
                || x == VK_RCONTROL.0
                || x == VK_SHIFT.0
                || x == VK_LSHIFT.0
                || x == VK_RSHIFT.0
                || x == VK_MENU.0
                || x == VK_LMENU.0
                || x == VK_RMENU.0
                || x == VK_LWIN.0
                || x == VK_RWIN.0
        )
    }

    fn format_vk_label(vk: u32, mods: ModifierFlags) -> String {
        let mut parts: Vec<String> = Vec::new();
        if mods.ctrl {
            parts.push("Ctrl".into());
        }
        if mods.alt {
            parts.push("Alt".into());
        }
        if mods.shift {
            parts.push("Shift".into());
        }
        if mods.meta {
            parts.push("Win".into());
        }
        let key = match vk {
            0x08 => "Backspace".into(),
            0x09 => "Tab".into(),
            0x0D => "Enter".into(),
            0x1B => "Esc".into(),
            0x20 => "Space".into(),
            0x25 => "←".into(),
            0x26 => "↑".into(),
            0x27 => "→".into(),
            0x28 => "↓".into(),
            0x2E => "Del".into(),
            0x30..=0x39 => ((vk as u8) as char).to_string(),
            0x41..=0x5A => ((vk as u8) as char).to_string(),
            0x70..=0x7B => format!("F{}", vk - 0x6F),
            _ => return String::new(),
        };
        parts.push(key);
        parts.join("+")
    }

    unsafe extern "system" fn keyboard_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        if code >= 0 {
            if let Some(ctx) = CTX.get() {
                let kb = &*(lparam.0 as *const KBDLLHOOKSTRUCT);
                let msg = wparam.0 as u32;
                let now = ctx.start.elapsed().as_secs_f64();
                let mut mods = current_modifiers();
                let is_down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
                let is_up = msg == WM_KEYUP || msg == WM_SYSKEYUP;

                // Synchronize the triggering modifier itself because GetAsyncKeyState can lag by one hook frame.
                let vk = kb.vkCode;
                if vk == VK_CONTROL.0 as u32 || vk == VK_LCONTROL.0 as u32 || vk == VK_RCONTROL.0 as u32 {
                    mods.ctrl = is_down;
                } else if vk == VK_SHIFT.0 as u32 || vk == VK_LSHIFT.0 as u32 || vk == VK_RSHIFT.0 as u32 {
                    mods.shift = is_down;
                } else if vk == VK_MENU.0 as u32 || vk == VK_LMENU.0 as u32 || vk == VK_RMENU.0 as u32 {
                    mods.alt = is_down;
                } else if vk == VK_LWIN.0 as u32 || vk == VK_RWIN.0 as u32 {
                    mods.meta = is_down;
                }

                if is_modifier_vk(vk) && (is_down || is_up) {
                    let gestures_muted = ctx.state.settings.lock().unwrap().gestures_muted;
                    if !gestures_muted {
                        let actions = ctx.state.gestures.lock().unwrap().handle_flags(mods, now);
                        for action in actions {
                            dispatch_gesture(&ctx.app, &ctx.state, action);
                        }
                    }
                } else if is_down {
                    ctx.state
                        .gestures
                        .lock()
                        .unwrap()
                        .handle_interruption(Some(mods));

                    let label = format_vk_label(vk, mods);
                    if !label.is_empty() {
                        if let Some(snap) = ctx.state.input_overlay.lock().unwrap().push_key(label, now) {
                            let _ = ctx.app.emit("ochi://input-overlay", snap);
                        }
                    }
                }
            }
        }
        CallNextHookEx(HHOOK::default(), code, wparam, lparam)
    }

    unsafe extern "system" fn mouse_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        if code >= 0 {
            if let Some(ctx) = CTX.get() {
                let msg = wparam.0 as u32;
                let button = match msg {
                    WM_LBUTTONDOWN => Some(MouseButtonKind::Left),
                    WM_RBUTTONDOWN => Some(MouseButtonKind::Right),
                    WM_MBUTTONDOWN => Some(MouseButtonKind::Middle),
                    _ => None,
                };
                if let Some(btn) = button {
                    let mods = current_modifiers();
                    ctx.state
                        .gestures
                        .lock()
                        .unwrap()
                        .handle_interruption(Some(mods));

                    let ms = &*(lparam.0 as *const MSLLHOOKSTRUCT);
                    let now = ctx.start.elapsed().as_secs_f64();
                    if let Some(snap) = ctx.state.input_overlay.lock().unwrap().push_click(
                        ms.pt.x as f64,
                        ms.pt.y as f64,
                        btn,
                        now,
                    ) {
                        let _ = ctx.app.emit("ochi://input-overlay", snap);
                    }
                }
            }
        }
        CallNextHookEx(HHOOK::default(), code, wparam, lparam)
    }

    unsafe fn register_all_hotkeys(hwnd: HWND, state: &Arc<AppState>) {
        let bindings: [(i32, HOT_KEY_MODIFIERS, u32, &str); 6] = [
            (HOTKEY_TOGGLE_SHELF, MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, b'K' as u32, "Alt+Shift+K"),
            (HOTKEY_PASTE_PLAIN, MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, b'V' as u32, "Alt+Shift+V"),
            (HOTKEY_SCREENSHOT, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, b'4' as u32, "Ctrl+Alt+Shift+4"),
            (HOTKEY_RECORD_REGION, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, b'5' as u32, "Ctrl+Alt+Shift+5"),
            (HOTKEY_COPY_OCR, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, b'7' as u32, "Ctrl+Alt+Shift+7"),
            (HOTKEY_REPEAT_SCREENSHOT, MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, b'8' as u32, "Ctrl+Alt+Shift+8"),
        ];

        let mut registered = 0usize;
        let mut failed: Vec<&str> = Vec::new();
        for (id, mods, vk, label) in bindings {
            let _ = UnregisterHotKey(hwnd, id);
            if RegisterHotKey(hwnd, id, mods, vk).is_ok() {
                registered += 1;
            } else {
                failed.push(label);
            }
        }
        state.hotkeys_registered.store(registered, Ordering::Relaxed);
        *state.hotkey_conflict.lock().unwrap() = if failed.is_empty() {
            None
        } else {
            Some(format!("Held by another app: {}", failed.join(", ")))
        };
    }

    unsafe extern "system" fn wnd_proc(
        hwnd: HWND,
        msg: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        if let Some(ctx) = CTX.get() {
            match msg {
                WM_HOTKEY => {
                    dispatch_hotkey(&ctx.app, &ctx.state, wparam.0 as i32);
                    return LRESULT(0);
                }
                WM_POWERBROADCAST => {
                    let event = wparam.0 as u32;
                    if event == PBT_APMRESUMEAUTOMATIC || event == PBT_APMRESUMESUSPEND {
                        ctx.state.gestures.lock().unwrap().reset();
                        register_all_hotkeys(hwnd, &ctx.state);
                    }
                }
                WM_WTSSESSION_CHANGE => {
                    if wparam.0 as u32 == WTS_SESSION_UNLOCK {
                        ctx.state.gestures.lock().unwrap().reset();
                        register_all_hotkeys(hwnd, &ctx.state);
                    }
                }
                _ => {}
            }
        }
        DefWindowProcW(hwnd, msg, wparam, lparam)
    }

    unsafe {
        let class_name: Vec<u16> = "OchiGlobalInputWindow\0".encode_utf16().collect();
        let hinstance = GetModuleHandleW(None).unwrap_or_default();
        let wc = WNDCLASSW {
            lpfnWndProc: Some(wnd_proc),
            hInstance: hinstance.into(),
            lpszClassName: PCWSTR(class_name.as_ptr()),
            ..Default::default()
        };
        RegisterClassW(&wc);

        let Ok(hwnd) = CreateWindowExW(
            Default::default(),
            PCWSTR(class_name.as_ptr()),
            PCWSTR(class_name.as_ptr()),
            Default::default(),
            0,
            0,
            0,
            0,
            HWND_MESSAGE,
            None,
            hinstance,
            None,
        ) else {
            return;
        };

        let _ = WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION);
        register_all_hotkeys(hwnd, &state);

        let kb_hook = SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard_hook), hinstance, 0).ok();
        let ms_hook = SetWindowsHookExW(WH_MOUSE_LL, Some(mouse_hook), hinstance, 0).ok();
        state
            .hook_active
            .store(kb_hook.is_some(), Ordering::Relaxed);

        let mut msg = MSG::default();
        while GetMessageW(&mut msg, HWND::default(), 0, 0).as_bool() {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }

        if let Some(h) = kb_hook {
            let _ = UnhookWindowsHookEx(h);
        }
        if let Some(h) = ms_hook {
            let _ = UnhookWindowsHookEx(h);
        }
        let _ = WTSUnRegisterSessionNotification(hwnd);
    }
}

#[cfg(windows)]
fn dispatch_gesture(app: &AppHandle, state: &Arc<AppState>, action: GestureAction) {
    let hotkeys = state.settings.lock().unwrap().hotkeys.clone();
    match action {
        GestureAction::Dictate if hotkeys.double_ctrl_dictate => {
            crate::dictation::toggle_dictation_async(app.clone(), Arc::clone(state));
        }
        GestureAction::Draw if hotkeys.double_shift_draw => {
            crate::toggle_draw_window(app, state);
        }
        GestureAction::VideoRecord if hotkeys.double_ctrl_shift_record => {
            crate::capture::toggle_or_pick_recording(app, state);
        }
        _ => {}
    }
}

#[cfg(windows)]
fn dispatch_hotkey(app: &AppHandle, state: &Arc<AppState>, id: i32) {
    match id {
        HOTKEY_TOGGLE_SHELF => crate::toggle_shelf_window(app, state),
        HOTKEY_PASTE_PLAIN => {
            let newest = state
                .store
                .lock()
                .unwrap()
                .list(None, None, false, 1)
                .ok()
                .and_then(|v| v.into_iter().next());
            if let Some(clip) = newest {
                let target = crate::win32_window::foreground_window_handle();
                if crate::clipboard::write_clip_to_clipboard(state, &clip.id, true).is_ok() {
                    if state.settings.lock().unwrap().auto_paste {
                        crate::win32_window::restore_foreground_window(target);
                        crate::win32_window::send_ctrl_v();
                    }
                }
            }
        }
        HOTKEY_SCREENSHOT => crate::open_region_picker(app, state, "screenshot"),
        HOTKEY_RECORD_REGION => crate::capture::toggle_or_pick_recording(app, state),
        HOTKEY_COPY_OCR => crate::open_region_picker(app, state, "ocr"),
        HOTKEY_REPEAT_SCREENSHOT => {
            let last = *state.last_capture_rect.lock().unwrap();
            if let Some(rect) = last {
                let app_c = app.clone();
                let st_c = Arc::clone(state);
                std::thread::spawn(move || {
                    let _ = crate::capture::capture_screenshot(&app_c, &st_c, rect, false);
                });
            } else {
                crate::open_region_picker(app, state, "screenshot");
            }
        }
        _ => {}
    }
}
