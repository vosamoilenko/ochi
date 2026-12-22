use std::io::Cursor;
use std::path::Path;

/// Upscales small UI/code crops 2x before handing them to Windows OCR so small fonts read reliably,
/// while staying below WinRT's `MaxImageDimension` cap.
#[cfg(windows)]
fn prepare_ocr_bytes(raw: Vec<u8>, max_dim: u32) -> Vec<u8> {
    let Ok(img) = image::load_from_memory(&raw) else {
        return raw;
    };
    let (w, h) = (img.width(), img.height());
    let longest = w.max(h);
    if longest == 0 || longest >= 1200 || longest.saturating_mul(2) > max_dim {
        return raw;
    }
    let upscaled = img.resize_exact(w * 2, h * 2, image::imageops::FilterType::CatmullRom);
    let mut out = Cursor::new(Vec::new());
    if upscaled.write_to(&mut out, image::ImageFormat::Png).is_ok() {
        out.into_inner()
    } else {
        raw
    }
}

/// Recognizes text in an image file using Windows 10/11 built-in `Windows.Media.Ocr.OcrEngine`
/// (100% on-device, zero external downloads).
#[cfg(windows)]
pub fn recognize_image_file(path: &Path) -> Result<String, String> {
    use windows::Graphics::Imaging::BitmapDecoder;
    use windows::Media::Ocr::OcrEngine;
    use windows::Storage::Streams::{DataWriter, InMemoryRandomAccessStream};

    let raw_bytes = std::fs::read(path).map_err(|e| format!("read image for OCR failed: {e}"))?;
    let engine = OcrEngine::TryCreateFromUserProfileLanguages()
        .or_else(|_| {
            let langs = OcrEngine::AvailableRecognizerLanguages()?;
            let first = langs.GetAt(0)?;
            OcrEngine::TryCreateFromLanguage(&first)
        })
        .map_err(|e| format!("Windows OCR engine unavailable: {e}"))?;

    let max_dim = OcrEngine::MaxImageDimension().unwrap_or(4096);
    let bytes = prepare_ocr_bytes(raw_bytes, max_dim);

    let stream = InMemoryRandomAccessStream::new().map_err(|e| e.to_string())?;
    let writer = DataWriter::CreateDataWriter(&stream).map_err(|e| e.to_string())?;
    writer.WriteBytes(&bytes).map_err(|e| e.to_string())?;
    writer
        .StoreAsync()
        .map_err(|e| e.to_string())?
        .get()
        .map_err(|e| e.to_string())?;
    writer
        .FlushAsync()
        .map_err(|e| e.to_string())?
        .get()
        .map_err(|e| e.to_string())?;
    let _ = writer.DetachStream();
    stream.Seek(0).map_err(|e| e.to_string())?;

    let decoder = BitmapDecoder::CreateAsync(&stream)
        .map_err(|e| e.to_string())?
        .get()
        .map_err(|e| e.to_string())?;
    let bitmap = decoder
        .GetSoftwareBitmapAsync()
        .map_err(|e| e.to_string())?
        .get()
        .map_err(|e| e.to_string())?;
    let result = engine
        .RecognizeAsync(&bitmap)
        .map_err(|e| e.to_string())?
        .get()
        .map_err(|e| e.to_string())?;

    let lines = result.Lines().map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    let count = lines.Size().unwrap_or(0);
    for i in 0..count {
        if let Ok(line) = lines.GetAt(i) {
            if let Ok(text) = line.Text() {
                let s = text.to_string();
                if !s.trim().is_empty() {
                    out.push(s);
                }
            }
        }
    }
    Ok(out.join("\n"))
}

#[cfg(not(windows))]
pub fn recognize_image_file(_path: &Path) -> Result<String, String> {
    let _ = Cursor::new(Vec::<u8>::new());
    Ok(String::new())
}
