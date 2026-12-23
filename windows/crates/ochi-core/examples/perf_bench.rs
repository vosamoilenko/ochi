use image::{Rgba, RgbaImage};
use ochi_core::classifier::classify_text;
use ochi_core::eyes::{EyesEngine, SurfaceState};
use ochi_core::gestures::{DoubleTapGesture, DoubleTapInput};
use ochi_core::models::{CapturePreset, NewClip};
use ochi_core::shrink::shrink_image;
use ochi_core::store::ClipStore;
use serde::Serialize;
use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::hint::black_box;
use std::path::PathBuf;
use std::time::Instant;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BenchResult {
    id: String,
    suite: String,
    iterations: usize,
    warmup: usize,
    min_ms: f64,
    p50_ms: f64,
    p95_ms: f64,
    p99_ms: f64,
    max_ms: f64,
    mean_ms: f64,
    stddev_ms: f64,
    total_ms: f64,
    ops_per_sec: f64,
    throughput_mbs: Option<f64>,
    cpu_user_ms: f64,
    cpu_sys_ms: f64,
    footprint_before_bytes: u64,
    footprint_after_bytes: u64,
    footprint_delta_bytes: i64,
    footprint_peak_bytes: u64,
    meta: BTreeMap<String, String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Report {
    schema_version: u32,
    suite_origin: String,
    benchmarks: Vec<BenchResult>,
}

fn percentile(sorted: &[f64], p: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    if sorted.len() == 1 {
        return sorted[0];
    }
    let rank = p * (sorted.len() - 1) as f64;
    let lo = rank.floor() as usize;
    let hi = (lo + 1).min(sorted.len() - 1);
    let frac = rank - lo as f64;
    sorted[lo] + (sorted[hi] - sorted[lo]) * frac
}

fn measure<F>(id: &str, suite: &str, warmup: usize, iterations: usize, meta: &[(&str, &str)], mut f: F) -> BenchResult
where
    F: FnMut(),
{
    for _ in 0..warmup {
        f();
    }
    let mut samples = Vec::with_capacity(iterations);
    let wall_start = Instant::now();
    for _ in 0..iterations {
        let t0 = Instant::now();
        f();
        samples.push(t0.elapsed().as_secs_f64() * 1000.0);
    }
    let total_ms = wall_start.elapsed().as_secs_f64() * 1000.0;
    samples.sort_by(|a, b| a.total_cmp(b));
    let n = samples.len().max(1) as f64;
    let mean = samples.iter().sum::<f64>() / n;
    let var = samples.iter().map(|x| (x - mean).powi(2)).sum::<f64>() / n;
    let p50 = percentile(&samples, 0.50);
    let p95 = percentile(&samples, 0.95);
    let p99 = percentile(&samples, 0.99);
    let ops = if p50 > 0.0 { 1000.0 / p50 } else { 0.0 };

    println!(
        "{:<38} {:>6} {:>9.3} {:>9.3} {:>9.3} {:>10.1}",
        id,
        iterations,
        p50,
        p95,
        samples.last().copied().unwrap_or(0.0),
        ops
    );

    let mut meta_map = BTreeMap::new();
    for (k, v) in meta {
        meta_map.insert((*k).to_string(), (*v).to_string());
    }

    BenchResult {
        id: id.to_string(),
        suite: suite.to_string(),
        iterations,
        warmup,
        min_ms: samples.first().copied().unwrap_or(0.0),
        p50_ms: p50,
        p95_ms: p95,
        p99_ms: p99,
        max_ms: samples.last().copied().unwrap_or(0.0),
        mean_ms: mean,
        stddev_ms: var.sqrt(),
        total_ms,
        ops_per_sec: ops,
        throughput_mbs: None,
        cpu_user_ms: 0.0,
        cpu_sys_ms: 0.0,
        footprint_before_bytes: 0,
        footprint_after_bytes: 0,
        footprint_delta_bytes: 0,
        footprint_peak_bytes: 0,
        meta: meta_map,
    }
}

fn main() {
    let out_path = env::args().nth(1).map(PathBuf::from);
    println!(
        "{:<38} {:>6} {:>9} {:>9} {:>9} {:>10}",
        "benchmark", "iters", "p50 ms", "p95 ms", "max ms", "ops/s"
    );

    let mut results = Vec::new();

    // 1. Classifier batch (1,000 mixed inputs)
    let samples = [
        "Plain English clipboard note about latency and power.",
        "https://github.com/vosamoilenko/ochi/pull/13",
        "#4F46E5",
        "rgba(255, 128, 64, 0.8)",
        "linear-gradient(90deg, #DF3000 0%, #004373 100%)",
        "sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789",
        "fn main() {\n    println!(\"hello\");\n}",
        r"C:\Users\dev\Documents\report.pdf",
    ];
    results.push(measure("rust.classifier.batch_800", "rust", 5, 60, &[("inputs", "800")], || {
        let mut acc = 0usize;
        for _ in 0..100 {
            for s in &samples {
                acc += classify_text(s).kind as usize;
            }
        }
        black_box(acc);
    }));

    // 2. EyesEngine 60s @ 60Hz (3,600 ticks)
    results.push(measure("rust.eyes.sim_60s_3600_ticks", "rust", 3, 50, &[("ticks", "3600")], || {
        let mut engine = EyesEngine::default();
        engine.set_surface(SurfaceState::default());
        let mut acc = 0.0f32;
        for i in 0..3600 {
            if i % 3 == 0 {
                let t = i as f32 / 60.0;
                engine.set_pointer_normalized(t.sin(), (t * 0.6).cos());
            }
            let st = engine.tick(1.0 / 60.0);
            acc += st.gaze_x + st.blink;
        }
        black_box(acc);
    }));

    // 3. DoubleTapGesture 10,000 events
    results.push(measure("rust.gestures.double_tap_10k", "rust", 5, 60, &[("events", "10000")], || {
        let mut g = DoubleTapGesture::default();
        let mut triggers = 0usize;
        for i in 0..10_000 {
            let t = i as f64 * 0.05;
            let held = i % 2 == 0;
            let (next, fired) = g.next(DoubleTapInput::Modifiers { held, others: false, at: t });
            g = next;
            if fired {
                triggers += 1;
            }
        }
        black_box(triggers);
    }));

    // 4. SQLite ClipStore (disk WAL) upsert + search across 5,000 rows
    let tmp = env::temp_dir().join(format!("ochi-core-perf-{}", std::process::id()));
    let _ = fs::remove_dir_all(&tmp);
    fs::create_dir_all(&tmp).expect("create temp dir");
    let mut store = ClipStore::open(&tmp).expect("open store");

    let mut seq = 0usize;
    results.push(measure("rust.store.upsert_disk", "rust", 10, 400, &[("mode", "WAL")], || {
        seq += 1;
        let rec = store
            .upsert(NewClip {
                kind: None,
                text: format!("Rust SQLite clip #{seq} measuring WAL write throughput"),
                ocr_text: None,
                source_app: Some("code.exe".into()),
                blob_path: None,
                image_width: None,
                image_height: None,
            })
            .expect("upsert");
        black_box(rec.id);
    }));

    for i in seq..5_000 {
        store
            .upsert(NewClip {
                kind: None,
                text: format!("Seeded Windows clip #{i} with searchable token performance_audit"),
                ocr_text: None,
                source_app: Some("chrome.exe".into()),
                blob_path: None,
                image_width: None,
                image_height: None,
            })
            .expect("seed");
    }

    results.push(measure("rust.store.list_recent_5k", "rust", 5, 50, &[("rows", "5000")], || {
        let rows = store.list(None, None, false, 100).expect("list");
        black_box(rows.len());
    }));

    results.push(measure("rust.store.search_like_5k", "rust", 5, 40, &[("rows", "5000")], || {
        let rows = store.list(Some("performance_audit"), None, false, 50).expect("search");
        black_box(rows.len());
    }));

    // 5. Image shrink (2560x1440 PNG -> JPEG Small preset)
    let src_img = tmp.join("src-1440p.png");
    let dst_img = tmp.join("dst-small.jpg");
    let mut img = RgbaImage::new(2560, 1440);
    for (x, y, px) in img.enumerate_pixels_mut() {
        *px = Rgba([(x % 256) as u8, (y % 256) as u8, ((x + y) % 256) as u8, 255]);
    }
    img.save(&src_img).expect("save src png");

    results.push(measure("rust.shrink.image_1440p_to_jpg", "rust", 1, 5, &[("size", "2560x1440")], || {
        let res = shrink_image(&src_img, &dst_img, CapturePreset::Small).expect("shrink");
        black_box(res.output_bytes);
    }));

    let _ = fs::remove_dir_all(&tmp);

    if let Some(path) = out_path {
        if let Some(parent) = path.parent() {
            let _ = fs::create_dir_all(parent);
        }
        let report = Report {
            schema_version: 1,
            suite_origin: "ochi-core-rust".into(),
            benchmarks: results,
        };
        let json = serde_json::to_string_pretty(&report).expect("serialize report");
        fs::write(&path, json + "\n").expect("write report");
    }
}
