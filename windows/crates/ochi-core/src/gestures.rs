use serde::{Deserialize, Serialize};

/// Modifier flags normalized across platforms (Win32 `WH_KEYBOARD_LL` and tests).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ModifierFlags {
    pub ctrl: bool,
    pub shift: bool,
    pub alt: bool,
    pub meta: bool,
}

impl ModifierFlags {
    pub const NONE: Self = Self {
        ctrl: false,
        shift: false,
        alt: false,
        meta: false,
    };

    pub fn any(&self) -> bool {
        self.ctrl || self.shift || self.alt || self.meta
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum DoubleTapInput {
    Modifiers { held: bool, others: bool, at: f64 },
    Interruption { modifiers_held: Option<bool> },
}

/// One modifier tapped on its own `TAPS` times in a row.
/// Includes the fix where interruptions only set `awaits_clear` when the modifier is actually held,
/// so normal typing or mouse clicks never swallow the first tap of the next double-tap.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct DoubleTapGesture {
    pressed_at: Option<f64>,
    count: u8,
    last_tap: Option<f64>,
    awaits_clear: bool,
}

impl DoubleTapGesture {
    pub const TAPS: u8 = 2;
    pub const WINDOW_SECS: f64 = 0.40;
    pub const LONGEST_TAP_SECS: f64 = 0.25;

    pub fn next(self, input: DoubleTapInput) -> (Self, bool) {
        match input {
            DoubleTapInput::Interruption { modifiers_held } => {
                let needs_clear = modifiers_held.unwrap_or(self.pressed_at.is_some() || self.awaits_clear);
                (
                    Self {
                        awaits_clear: needs_clear,
                        ..Self::default()
                    },
                    false,
                )
            }
            DoubleTapInput::Modifiers { held, others, at } => {
                if others {
                    return (
                        Self {
                            awaits_clear: true,
                            ..Self::default()
                        },
                        false,
                    );
                }
                if self.awaits_clear {
                    if !held {
                        return (Self::default(), false);
                    }
                    return (self, false);
                }
                if held {
                    if self.pressed_at.is_some() {
                        return (self, false);
                    }
                    let continues = self
                        .last_tap
                        .map(|t| at - t <= Self::WINDOW_SECS)
                        .unwrap_or(false);
                    return (
                        Self {
                            pressed_at: Some(at),
                            count: if continues { self.count } else { 0 },
                            last_tap: self.last_tap,
                            awaits_clear: false,
                        },
                        false,
                    );
                }
                let Some(pressed_at) = self.pressed_at else {
                    return (Self::default(), false);
                };
                if at - pressed_at > Self::LONGEST_TAP_SECS {
                    return (Self::default(), false);
                }
                if self.count + 1 == Self::TAPS {
                    return (Self::default(), true);
                }
                (
                    Self {
                        pressed_at: None,
                        count: self.count + 1,
                        last_tap: Some(at),
                        awaits_clear: false,
                    },
                    false,
                )
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum ChordDoubleTapInput {
    Modifiers {
        held_count: u8,
        required: u8,
        others: bool,
        at: f64,
    },
    Interruption {
        modifiers_held: Option<bool>,
    },
}

/// Two modifiers pressed together as a chord (e.g. Ctrl+Shift) and tapped twice in a row.
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct ChordDoubleTapGesture {
    pressed_at: Option<f64>,
    reached_chord: bool,
    count: u8,
    last_tap: Option<f64>,
    awaits_clear: bool,
}

impl ChordDoubleTapGesture {
    pub const TAPS: u8 = 2;
    pub const WINDOW_SECS: f64 = 0.45;
    pub const LONGEST_TAP_SECS: f64 = 0.30;

    pub fn next(self, input: ChordDoubleTapInput) -> (Self, bool) {
        match input {
            ChordDoubleTapInput::Interruption { modifiers_held } => {
                let needs_clear = modifiers_held.unwrap_or(self.pressed_at.is_some() || self.awaits_clear);
                (
                    Self {
                        awaits_clear: needs_clear,
                        ..Self::default()
                    },
                    false,
                )
            }
            ChordDoubleTapInput::Modifiers {
                held_count,
                required,
                others,
                at,
            } => {
                if others {
                    return (
                        Self {
                            awaits_clear: true,
                            ..Self::default()
                        },
                        false,
                    );
                }
                if self.awaits_clear {
                    if held_count == 0 {
                        return (Self::default(), false);
                    }
                    return (self, false);
                }
                if held_count >= required {
                    let start = self.pressed_at.unwrap_or(at);
                    let continues = self
                        .last_tap
                        .map(|t| start - t <= Self::WINDOW_SECS)
                        .unwrap_or(false);
                    let active_count = if self.pressed_at.is_some() {
                        self.count
                    } else if continues {
                        self.count
                    } else {
                        0
                    };
                    return (
                        Self {
                            pressed_at: Some(start),
                            reached_chord: true,
                            count: active_count,
                            last_tap: self.last_tap,
                            awaits_clear: false,
                        },
                        false,
                    );
                }
                if held_count > 0 {
                    if self.reached_chord {
                        return (self, false);
                    }
                    let start = self.pressed_at.unwrap_or(at);
                    let continues = self
                        .last_tap
                        .map(|t| start - t <= Self::WINDOW_SECS)
                        .unwrap_or(false);
                    let active_count = if self.pressed_at.is_some() {
                        self.count
                    } else if continues {
                        self.count
                    } else {
                        0
                    };
                    return (
                        Self {
                            pressed_at: Some(start),
                            reached_chord: false,
                            count: active_count,
                            last_tap: self.last_tap,
                            awaits_clear: false,
                        },
                        false,
                    );
                }
                let Some(pressed_at) = self.pressed_at else {
                    return (Self::default(), false);
                };
                if !self.reached_chord || at - pressed_at > Self::LONGEST_TAP_SECS {
                    return (Self::default(), false);
                }
                if self.count + 1 == Self::TAPS {
                    return (Self::default(), true);
                }
                (
                    Self {
                        pressed_at: None,
                        reached_chord: false,
                        count: self.count + 1,
                        last_tap: Some(at),
                        awaits_clear: false,
                    },
                    false,
                )
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum GestureAction {
    Dictate,
    Draw,
    VideoRecord,
}

#[derive(Debug, Default, Clone, PartialEq)]
pub struct ModifierGestureRouter {
    dictate: DoubleTapGesture,
    draw: DoubleTapGesture,
    video_record: ChordDoubleTapGesture,
}

impl ModifierGestureRouter {
    pub fn reset(&mut self) {
        self.dictate = DoubleTapGesture::default();
        self.draw = DoubleTapGesture::default();
        self.video_record = ChordDoubleTapGesture::default();
    }

    pub fn handle_interruption(&mut self, flags: Option<ModifierFlags>) {
        let dictate_held = flags.map(|f| f.ctrl);
        let draw_held = flags.map(|f| f.shift);
        let video_held = flags.map(|f| f.ctrl || f.shift);
        self.dictate = self
            .dictate
            .next(DoubleTapInput::Interruption {
                modifiers_held: dictate_held,
            })
            .0;
        self.draw = self
            .draw
            .next(DoubleTapInput::Interruption {
                modifiers_held: draw_held,
            })
            .0;
        self.video_record = self
            .video_record
            .next(ChordDoubleTapInput::Interruption {
                modifiers_held: video_held,
            })
            .0;
    }

    pub fn handle_flags(&mut self, flags: ModifierFlags, at: f64) -> Vec<GestureAction> {
        let has_other_mods = flags.alt || flags.meta;
        let held_count = u8::from(flags.ctrl) + u8::from(flags.shift);
        let mut actions = Vec::new();

        let (next_video, video_fired) = self.video_record.next(ChordDoubleTapInput::Modifiers {
            held_count,
            required: 2,
            others: has_other_mods,
            at,
        });
        self.video_record = next_video;
        if video_fired {
            actions.push(GestureAction::VideoRecord);
        }

        let (next_dictate, dictate_fired) = self.dictate.next(DoubleTapInput::Modifiers {
            held: flags.ctrl,
            others: flags.shift || has_other_mods,
            at,
        });
        self.dictate = next_dictate;
        if dictate_fired {
            actions.push(GestureAction::Dictate);
        }

        let (next_draw, draw_fired) = self.draw.next(DoubleTapInput::Modifiers {
            held: flags.shift,
            others: flags.ctrl || has_other_mods,
            at,
        });
        self.draw = next_draw;
        if draw_fired {
            actions.push(GestureAction::Draw);
        }

        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ctrl() -> ModifierFlags {
        ModifierFlags {
            ctrl: true,
            ..ModifierFlags::NONE
        }
    }

    fn shift() -> ModifierFlags {
        ModifierFlags {
            shift: true,
            ..ModifierFlags::NONE
        }
    }

    fn ctrl_shift() -> ModifierFlags {
        ModifierFlags {
            ctrl: true,
            shift: true,
            ..ModifierFlags::NONE
        }
    }

    #[test]
    fn plain_click_before_double_taps_still_fires_all_gestures() {
        let mut router = ModifierGestureRouter::default();

        router.handle_interruption(Some(ModifierFlags::NONE));
        let mut fired = Vec::new();
        fired.extend(router.handle_flags(ctrl(), 1.00));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 1.06));
        fired.extend(router.handle_flags(ctrl(), 1.18));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 1.24));
        assert_eq!(fired, vec![GestureAction::Dictate]);

        router.handle_interruption(Some(ModifierFlags::NONE));
        fired.clear();
        fired.extend(router.handle_flags(shift(), 2.00));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 2.06));
        fired.extend(router.handle_flags(shift(), 2.18));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 2.24));
        assert_eq!(fired, vec![GestureAction::Draw]);

        router.handle_interruption(Some(ModifierFlags::NONE));
        fired.clear();
        fired.extend(router.handle_flags(ctrl_shift(), 3.00));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 3.06));
        fired.extend(router.handle_flags(ctrl_shift(), 3.18));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 3.24));
        assert_eq!(fired, vec![GestureAction::VideoRecord]);
    }

    #[test]
    fn staggered_ctrl_shift_tab_release_never_misfires_dictate() {
        let mut router = ModifierGestureRouter::default();
        let mut fired = Vec::new();
        fired.extend(router.handle_flags(ctrl(), 0.00));
        fired.extend(router.handle_flags(ctrl_shift(), 0.02));
        router.handle_interruption(Some(ctrl_shift()));
        fired.extend(router.handle_flags(ctrl(), 0.08));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 0.12));
        fired.extend(router.handle_flags(ctrl(), 0.22));
        fired.extend(router.handle_flags(ModifierFlags::NONE, 0.28));
        assert!(fired.is_empty());
    }

    #[test]
    fn staggered_chord_double_tap_fires_video_record_only() {
        let mut router = ModifierGestureRouter::default();
        let events = [
            (ctrl(), 0.00),
            (ctrl_shift(), 0.02),
            (ctrl(), 0.08),
            (ModifierFlags::NONE, 0.10),
            (shift(), 0.22),
            (ctrl_shift(), 0.24),
            (shift(), 0.30),
            (ModifierFlags::NONE, 0.32),
        ];
        let mut fired = Vec::new();
        for (flags, t) in events {
            fired.extend(router.handle_flags(flags, t));
        }
        assert_eq!(fired, vec![GestureAction::VideoRecord]);
    }
}
