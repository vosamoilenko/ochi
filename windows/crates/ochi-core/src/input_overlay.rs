use crate::models::{InputOverlayMode, InputOverlaySettings};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MouseButtonKind {
    Left,
    Right,
    Middle,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct KeyBadge {
    pub id: u64,
    pub label: String,
    pub count: u32,
    pub created_at: f64,
    pub expires_at: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClickRipple {
    pub id: u64,
    pub x: f64,
    pub y: f64,
    pub button: MouseButtonKind,
    pub created_at: f64,
    pub expires_at: f64,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InputOverlaySnapshot {
    pub active: bool,
    pub badges: Vec<KeyBadge>,
    pub ripples: Vec<ClickRipple>,
}

pub struct InputOverlayReducer {
    next_id: u64,
    badges: Vec<KeyBadge>,
    ripples: Vec<ClickRipple>,
    recording: bool,
    settings: InputOverlaySettings,
}

impl Default for InputOverlayReducer {
    fn default() -> Self {
        Self {
            next_id: 1,
            badges: Vec::new(),
            ripples: Vec::new(),
            recording: false,
            settings: InputOverlaySettings::default(),
        }
    }
}

impl InputOverlayReducer {
    pub const KEY_TTL_SECS: f64 = 1.6;
    pub const CLICK_TTL_SECS: f64 = 0.55;
    pub const MAX_BADGES: usize = 5;

    pub fn update_settings(&mut self, settings: InputOverlaySettings) {
        self.settings = settings;
        if !self.is_active() {
            self.badges.clear();
            self.ripples.clear();
        }
    }

    pub fn set_recording(&mut self, recording: bool) {
        self.recording = recording;
        if !self.is_active() {
            self.badges.clear();
            self.ripples.clear();
        }
    }

    pub fn is_active(&self) -> bool {
        if !self.settings.shows_keys && !self.settings.shows_clicks {
            return false;
        }
        match self.settings.mode {
            InputOverlayMode::Off => false,
            InputOverlayMode::Recording => self.recording,
            InputOverlayMode::Always => true,
        }
    }

    pub fn push_key(&mut self, label: String, now: f64) -> Option<InputOverlaySnapshot> {
        if !self.is_active() || !self.settings.shows_keys || label.is_empty() {
            return None;
        }
        self.prune(now);
        if let Some(last) = self.badges.last_mut() {
            if last.label == label && now - last.created_at <= 0.75 {
                last.count += 1;
                last.expires_at = now + Self::KEY_TTL_SECS;
                return Some(self.snapshot());
            }
        }
        let id = self.next_id;
        self.next_id += 1;
        self.badges.push(KeyBadge {
            id,
            label,
            count: 1,
            created_at: now,
            expires_at: now + Self::KEY_TTL_SECS,
        });
        if self.badges.len() > Self::MAX_BADGES {
            let overflow = self.badges.len() - Self::MAX_BADGES;
            self.badges.drain(0..overflow);
        }
        Some(self.snapshot())
    }

    pub fn push_click(&mut self, x: f64, y: f64, button: MouseButtonKind, now: f64) -> Option<InputOverlaySnapshot> {
        if !self.is_active() || !self.settings.shows_clicks {
            return None;
        }
        self.prune(now);
        let id = self.next_id;
        self.next_id += 1;
        self.ripples.push(ClickRipple {
            id,
            x,
            y,
            button,
            created_at: now,
            expires_at: now + Self::CLICK_TTL_SECS,
        });
        Some(self.snapshot())
    }

    pub fn prune(&mut self, now: f64) -> bool {
        let before = (self.badges.len(), self.ripples.len());
        self.badges.retain(|b| b.expires_at > now);
        self.ripples.retain(|r| r.expires_at > now);
        before != (self.badges.len(), self.ripples.len())
    }

    pub fn snapshot(&self) -> InputOverlaySnapshot {
        InputOverlaySnapshot {
            active: self.is_active(),
            badges: self.badges.clone(),
            ripples: self.ripples.clone(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn coalesces_repeated_keys_and_respects_recording_mode() {
        let mut r = InputOverlayReducer::default();
        r.update_settings(InputOverlaySettings {
            mode: InputOverlayMode::Recording,
            shows_keys: true,
            shows_clicks: true,
            ..Default::default()
        });
        assert!(!r.is_active());
        assert!(r.push_key("Ctrl+C".into(), 1.0).is_none());

        r.set_recording(true);
        assert!(r.is_active());
        let s1 = r.push_key("Ctrl".into(), 1.0).unwrap();
        assert_eq!(s1.badges.len(), 1);
        assert_eq!(s1.badges[0].count, 1);

        let s2 = r.push_key("Ctrl".into(), 1.2).unwrap();
        assert_eq!(s2.badges.len(), 1);
        assert_eq!(s2.badges[0].count, 2);

        assert!(r.prune(5.0));
        assert!(r.snapshot().badges.is_empty());
    }
}
