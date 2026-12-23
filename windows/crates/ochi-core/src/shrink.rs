use crate::models::CapturePreset;
use image::imageops::FilterType;
use image::GenericImageView;
use std::io::BufWriter;
use std::path::{Path, PathBuf};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum ShrinkError {
    #[error("image error: {0}")]
    Image(#[from] image::ImageError),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ShrinkResult {
    pub output_path: PathBuf,
    pub source_bytes: u64,
    pub output_bytes: u64,
    pub skipped: bool,
}

/// Resizes and re-encodes an image to fit the selected Ochi capture preset.
pub fn shrink_image(
    source: &Path,
    dest: &Path,
    preset: CapturePreset,
) -> Result<ShrinkResult, ShrinkError> {
    let source_bytes = std::fs::metadata(source)?.len();
    let img = image::open(source)?;
    let (w, h) = img.dimensions();
    let max_side = preset.max_long_side();

    let resized = if w.max(h) > max_side {
        img.resize(max_side, max_side, FilterType::Triangle)
    } else {
        img
    };

    if let Some(parent) = dest.parent() {
        std::fs::create_dir_all(parent)?;
    }

    let ext = dest
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("png")
        .to_ascii_lowercase();

    match ext.as_str() {
        "jpg" | "jpeg" => {
            let out = BufWriter::with_capacity(64 * 1024, std::fs::File::create(dest)?);
            let mut enc = image::codecs::jpeg::JpegEncoder::new_with_quality(out, 82);
            match &resized {
                image::DynamicImage::ImageRgb8(rgb) => enc.encode_image(rgb)?,
                _ => enc.encode_image(&resized.to_rgb8())?,
            }
        }
        _ => {
            resized.save(dest)?;
        }
    }

    let output_bytes = std::fs::metadata(dest)?.len();
    Ok(ShrinkResult {
        output_path: dest.to_path_buf(),
        source_bytes,
        output_bytes,
        skipped: output_bytes >= source_bytes && w.max(h) <= max_side,
    })
}

/// Builds ffmpeg CLI arguments for shrinking a video to the target preset.
pub fn ffmpeg_shrink_video_args(source: &Path, dest: &Path, preset: CapturePreset) -> Vec<String> {
    let max_side = preset.max_long_side();
    let scale = format!(
        "scale='if(gt(iw,ih),min({0},iw),-2)':'if(gt(iw,ih),-2,min({0},ih))'",
        max_side
    );
    vec![
        "-y".into(),
        "-i".into(),
        source.to_string_lossy().into_owned(),
        "-vf".into(),
        scale,
        "-r".into(),
        preset.fps().to_string(),
        "-c:v".into(),
        "libx264".into(),
        "-preset".into(),
        "medium".into(),
        "-crf".into(),
        preset.crf().to_string(),
        "-pix_fmt".into(),
        "yuv420p".into(),
        "-c:a".into(),
        "aac".into(),
        "-b:a".into(),
        "128k".into(),
        "-movflags".into(),
        "+faststart".into(),
        dest.to_string_lossy().into_owned(),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgba, RgbaImage};

    #[test]
    fn downscales_large_images_to_preset_long_side() {
        let dir = tempfile::tempdir().unwrap();
        let src = dir.path().join("big.png");
        let dst = dir.path().join("small.jpg");
        let img = RgbaImage::from_pixel(2400, 1200, Rgba([13, 13, 15, 255]));
        img.save(&src).unwrap();

        let result = shrink_image(&src, &dst, CapturePreset::Small).unwrap();
        let out_img = image::open(&result.output_path).unwrap();
        assert_eq!(out_img.dimensions(), (1280, 640));
    }

    #[test]
    fn builds_valid_ffmpeg_shrink_args() {
        let args = ffmpeg_shrink_video_args(
            Path::new("in.mp4"),
            Path::new("out.mp4"),
            CapturePreset::Medium,
        );
        assert!(args.contains(&"libx264".to_string()));
        assert!(args.contains(&"30".to_string()));
        assert!(args.contains(&"23".to_string()));
    }
}
