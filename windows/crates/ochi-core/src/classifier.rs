use crate::models::ClipKind;
use regex::Regex;
use std::sync::OnceLock;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Classification {
    pub kind: ClipKind,
    pub language: Option<String>,
    pub color_hex: Option<String>,
}

pub fn classify_text(raw: &str) -> Classification {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Classification {
            kind: ClipKind::Text,
            language: None,
            color_hex: None,
        };
    }

    if is_secret(trimmed) {
        return Classification {
            kind: ClipKind::Secret,
            language: None,
            color_hex: None,
        };
    }

    if is_gradient(trimmed) {
        return Classification {
            kind: ClipKind::Gradient,
            language: None,
            color_hex: None,
        };
    }

    if let Some(hex) = parse_color_hex(trimmed) {
        return Classification {
            kind: ClipKind::Color,
            language: None,
            color_hex: Some(hex),
        };
    }

    if is_url(trimmed) {
        return Classification {
            kind: ClipKind::Link,
            language: None,
            color_hex: None,
        };
    }

    if is_file_path(trimmed) {
        return Classification {
            kind: ClipKind::File,
            language: None,
            color_hex: None,
        };
    }

    if let Some(lang) = detect_code(trimmed) {
        return Classification {
            kind: ClipKind::Code,
            language: Some(lang),
            color_hex: None,
        };
    }

    Classification {
        kind: ClipKind::Text,
        language: None,
        color_hex: None,
    }
}

fn is_secret(s: &str) -> bool {
    static SECRET_RE: OnceLock<Regex> = OnceLock::new();
    let re = SECRET_RE.get_or_init(|| {
        Regex::new(
            r"(?x)
            ^(?:
                sk-[A-Za-z0-9_-]{20,}
                | sk-ant-[A-Za-z0-9_-]{20,}
                | ghp_[A-Za-z0-9]{30,}
                | github_pat_[A-Za-z0-9_]{30,}
                | xox[baprs]-[A-Za-z0-9-]{20,}
                | AKIA[0-9A-Z]{16}
                | AIza[0-9A-Za-z\-_]{35}
                | -----BEGIN\s+(?:RSA\s+|EC\s+|OPENSSH\s+)?PRIVATE\s+KEY-----
            )
            ",
        )
        .expect("valid secret regex")
    });
    re.is_match(s)
}

fn is_url(s: &str) -> bool {
    !s.contains(char::is_whitespace)
        && (s.starts_with("https://") || s.starts_with("http://"))
        && s.len() > 10
        && s[8..].contains('.')
}

fn is_gradient(s: &str) -> bool {
    let lower = s.to_ascii_lowercase();
    (lower.starts_with("linear-gradient(")
        || lower.starts_with("radial-gradient(")
        || lower.starts_with("conic-gradient("))
        && lower.ends_with(')')
}

fn parse_color_hex(s: &str) -> Option<String> {
    static HEX_RE: OnceLock<Regex> = OnceLock::new();
    let hex_re = HEX_RE
        .get_or_init(|| Regex::new(r"^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$").unwrap());
    if let Some(cap) = hex_re.captures(s) {
        let digits = &cap[1];
        if digits.len() == 3 {
            let mut expanded = String::with_capacity(7);
            expanded.push('#');
            for ch in digits.chars() {
                expanded.push(ch);
                expanded.push(ch);
            }
            return Some(expanded.to_ascii_uppercase());
        }
        return Some(format!("#{}", digits[..6].to_ascii_uppercase()));
    }

    static RGB_RE: OnceLock<Regex> = OnceLock::new();
    let rgb_re = RGB_RE.get_or_init(|| {
        Regex::new(r"^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})(?:\s*,\s*[0-9.]+)?\s*\)$")
            .unwrap()
    });
    if let Some(cap) = rgb_re.captures(s) {
        let r: u16 = cap[1].parse().ok()?;
        let g: u16 = cap[2].parse().ok()?;
        let b: u16 = cap[3].parse().ok()?;
        if r <= 255 && g <= 255 && b <= 255 {
            return Some(format!("#{:02X}{:02X}{:02X}", r, g, b));
        }
    }
    None
}

fn is_file_path(s: &str) -> bool {
    if s.contains('\n') {
        return false;
    }
    let bytes = s.as_bytes();
    // Windows drive path (C:\...) or UNC path (\\server\share)
    (bytes.len() >= 3 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' && (bytes[2] == b'\\' || bytes[2] == b'/'))
        || s.starts_with(r"\\")
}

fn detect_code(s: &str) -> Option<String> {
    if s.len() < 8 {
        return None;
    }
    let lower = s.to_ascii_lowercase();
    if (s.starts_with('{') && s.ends_with('}')) || (s.starts_with('[') && s.ends_with(']')) {
        if serde_json::from_str::<serde_json::Value>(s).is_ok() {
            return Some("json".to_string());
        }
    }
    if lower.starts_with("select ") && lower.contains(" from ") {
        return Some("sql".to_string());
    }
    if s.contains("fn ") && (s.contains("->") || s.contains("let mut ") || s.contains("impl ")) {
        return Some("rust".to_string());
    }
    if s.contains("function ")
        || s.contains("const ") && s.contains("=>")
        || s.contains("import ") && s.contains(" from ")
        || s.contains("interface ") && s.contains('{')
    {
        return Some("typescript".to_string());
    }
    if s.contains("def ") && s.contains(':') && (s.contains("return ") || s.contains("import ")) {
        return Some("python".to_string());
    }
    if s.starts_with("git ")
        || s.starts_with("curl ")
        || s.starts_with("docker ")
        || s.starts_with("pnpm ")
        || s.starts_with("cargo ")
        || s.starts_with("winget ")
    {
        return Some("shell".to_string());
    }

    // Multi-line generic code signal
    let lines: Vec<&str> = s.lines().collect();
    if lines.len() >= 2 {
        let mut score = 0usize;
        for token in ["{", "}", "=>", "==", "!=", "::", ";", "();", "</"] {
            if s.contains(token) {
                score += 1;
            }
        }
        if score >= 3 {
            return Some("code".to_string());
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_colors_and_gradients() {
        let c = classify_text("#e0a32e");
        assert_eq!(c.kind, ClipKind::Color);
        assert_eq!(c.color_hex.as_deref(), Some("#E0A32E"));

        let c2 = classify_text("rgb(13, 13, 15)");
        assert_eq!(c2.kind, ClipKind::Color);
        assert_eq!(c2.color_hex.as_deref(), Some("#0D0D0F"));

        let g = classify_text("linear-gradient(90deg, #0D0D0F, #E0A32E)");
        assert_eq!(g.kind, ClipKind::Gradient);
    }

    #[test]
    fn classifies_links_paths_code_and_secrets() {
        assert_eq!(classify_text("https://github.com/vosamoilenko/ochi").kind, ClipKind::Link);
        assert_eq!(classify_text(r"C:\Users\demo\Desktop\shot.png").kind, ClipKind::File);
        assert_eq!(classify_text("git rebase -i main").kind, ClipKind::Code);
        assert_eq!(
            classify_text("ghp_1234567890abcdefghijklmnopqrstuvwxyz").kind,
            ClipKind::Secret
        );
        assert_eq!(classify_text("just a normal sentence").kind, ClipKind::Text);
    }
}
