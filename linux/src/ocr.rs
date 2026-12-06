use super::{Rect, bounded_output_with_input, copy_to_clipboard, encode_png};
use anyhow::{Context, Result, ensure};
use image::RgbaImage;
use std::process::Command;
use std::time::Duration;

#[derive(Debug, Clone, serde::Serialize)]
pub struct TextWord {
    pub text: String,
    /// Box in top-left-origin input pixels.
    pub rect: Rect,
    pub confidence: f64,
    /// Offsets of the page, block, paragraph and line in reading order.
    pub line: [u32; 4],
}

pub fn recognize_text(image: &RgbaImage) -> Result<Vec<TextWord>> {
    ensure!(
        image.as_raw().len() <= 64 * 1024 * 1024,
        "Choose a smaller area for text recognition"
    );
    let mut png = Vec::new();
    encode_png(image, &mut png)?;
    let mut command = Command::new("tesseract");
    command
        .args(["stdin", "stdout", "tsv"])
        .env("OMP_THREAD_LIMIT", "2");
    let data = bounded_output_with_input(
        &mut command,
        8 * 1024 * 1024,
        Some(png),
        Duration::from_secs(30),
    )?;
    let tsv = String::from_utf8(data).context("Tesseract returned invalid UTF-8")?;
    let bounds = Rect {
        x: 0,
        y: 0,
        width: image.width(),
        height: image.height(),
    };
    Ok(tsv
        .lines()
        .skip(1)
        .filter_map(|row| parse_word(row, bounds))
        .collect())
}

fn parse_word(row: &str, bounds: Rect) -> Option<TextWord> {
    let fields: Vec<_> = row.splitn(12, '\t').collect();
    let [
        "5",
        page,
        block,
        paragraph,
        line,
        _,
        x,
        y,
        width,
        height,
        confidence,
        text,
    ] = fields.as_slice()
    else {
        return None;
    };
    let text = text.trim();
    if text.is_empty() {
        return None;
    }
    let rect = Rect {
        x: x.parse().ok()?,
        y: y.parse().ok()?,
        width: width.parse().ok()?,
        height: height.parse().ok()?,
    };
    let rect = bounds.intersection(rect)?;
    Some(TextWord {
        text: text.to_owned(),
        rect,
        confidence: confidence.parse().ok()?,
        line: [
            page.parse().ok()?,
            block.parse().ok()?,
            paragraph.parse().ok()?,
            line.parse().ok()?,
        ],
    })
}

pub fn copy_text(text: &str) -> Result<()> {
    copy_to_clipboard("text/plain;charset=utf-8", text.as_bytes())
}
