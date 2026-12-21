use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum EyeMood {
    Neutral,
    Focused,
    Recording,
    Transcribing,
    Sleepy,
    Happy,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SurfaceState {
    pub shelf_open: bool,
    pub pill_open: bool,
    pub recording: bool,
    pub transcribing: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EyesRenderState {
    pub visible: bool,
    pub gaze_x: f32,
    pub gaze_y: f32,
    pub blink: f32,
    pub mood: EyeMood,
    pub sleeping: bool,
    pub head_yaw: f32,
}

pub struct EyesEngine {
    target_x: f32,
    target_y: f32,
    gaze_x: f32,
    gaze_y: f32,
    blink_timer: f32,
    blink_phase: f32,
    idle_secs: f32,
    follows_pointer: bool,
    sleep_enabled: bool,
    surface: SurfaceState,
}

impl Default for EyesEngine {
    fn default() -> Self {
        Self {
            target_x: 0.0,
            target_y: 0.0,
            gaze_x: 0.0,
            gaze_y: 0.0,
            blink_timer: 3.4,
            blink_phase: 0.0,
            idle_secs: 0.0,
            follows_pointer: true,
            sleep_enabled: true,
            surface: SurfaceState::default(),
        }
    }
}

impl EyesEngine {
    pub const SLEEP_AFTER_SECS: f32 = 90.0;

    pub fn set_behavior(&mut self, follows_pointer: bool, sleep_enabled: bool) {
        self.follows_pointer = follows_pointer;
        self.sleep_enabled = sleep_enabled;
        if !follows_pointer {
            self.target_x = 0.0;
            self.target_y = 0.0;
        }
        if !sleep_enabled {
            self.idle_secs = 0.0;
        }
    }

    pub fn set_pointer_normalized(&mut self, nx: f32, ny: f32) {
        if !self.follows_pointer {
            return;
        }
        let clamped_x = nx.clamp(-1.0, 1.0);
        let clamped_y = ny.clamp(-1.0, 1.0);
        if (clamped_x - self.target_x).abs() > 0.004 || (clamped_y - self.target_y).abs() > 0.004 {
            self.idle_secs = 0.0;
        }
        self.target_x = clamped_x;
        self.target_y = clamped_y;
    }

    pub fn set_surface(&mut self, surface: SurfaceState) {
        if surface.recording || surface.transcribing || surface.shelf_open || surface.pill_open {
            self.idle_secs = 0.0;
        }
        self.surface = surface;
    }

    pub fn tick(&mut self, dt_secs: f32) -> EyesRenderState {
        let dt = dt_secs.clamp(0.0, 0.25);
        self.idle_secs += dt;

        let sleeping = self.sleep_enabled
            && self.idle_secs >= Self::SLEEP_AFTER_SECS
            && !self.surface.recording
            && !self.surface.transcribing;

        let follow = 1.0 - (-12.0 * dt).exp();
        let goal_x = if sleeping { 0.0 } else { self.target_x };
        let goal_y = if sleeping { 0.25 } else { self.target_y };
        self.gaze_x += (goal_x - self.gaze_x) * follow;
        self.gaze_y += (goal_y - self.gaze_y) * follow;

        // Natural blink cycle (~160ms close+open every 3.5-5.5s)
        let blink = if sleeping {
            1.0
        } else if self.blink_phase > 0.0 {
            self.blink_phase += dt / 0.16;
            if self.blink_phase >= 1.0 {
                self.blink_phase = 0.0;
                self.blink_timer = 3.8 + (self.gaze_x.abs() * 1.4);
                0.0
            } else {
                (self.blink_phase * std::f32::consts::PI).sin()
            }
        } else {
            self.blink_timer -= dt;
            if self.blink_timer <= 0.0 {
                self.blink_phase = 0.001;
            }
            0.0
        };

        let mood = if self.surface.recording {
            EyeMood::Recording
        } else if self.surface.transcribing {
            EyeMood::Transcribing
        } else if sleeping {
            EyeMood::Sleepy
        } else {
            EyeMood::Neutral
        };

        let visible = !self.surface.shelf_open && !self.surface.pill_open;

        EyesRenderState {
            visible,
            gaze_x: self.gaze_x,
            gaze_y: self.gaze_y,
            blink,
            mood,
            sleeping,
            head_yaw: self.gaze_x * 0.22,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn eyes_hide_when_shelf_opens_and_sleep_when_idle() {
        let mut engine = EyesEngine::default();
        engine.set_pointer_normalized(0.8, -0.4);
        let state = engine.tick(0.05);
        assert!(state.visible);
        assert!(state.gaze_x > 0.1);
        assert!(!state.sleeping);

        engine.set_surface(SurfaceState {
            shelf_open: true,
            ..Default::default()
        });
        assert!(!engine.tick(0.016).visible);

        engine.set_surface(SurfaceState::default());
        for _ in 0..400 {
            engine.tick(0.25);
        }
        let asleep = engine.tick(0.25);
        assert!(asleep.sleeping);
        assert_eq!(asleep.mood, EyeMood::Sleepy);
    }
}
