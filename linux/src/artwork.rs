//! Paint capture-local annotation geometry into a transparent Cairo layer.
use anyhow::{Context, Result, ensure};
use image::{Pixel, Rgba, RgbaImage};
use std::ffi::{CString, c_char, c_double, c_int, c_void};
use std::ptr::NonNull;

use crate::model::{Mark, Point, Rect, TextAlignment, Tool};

#[link(name = "cairo")]
unsafe extern "C" {
    fn cairo_image_surface_create(format: c_int, w: c_int, h: c_int) -> *mut c_void;
    fn cairo_image_surface_create_for_data(
        data: *mut u8,
        format: c_int,
        w: c_int,
        h: c_int,
        stride: c_int,
    ) -> *mut c_void;
    fn cairo_surface_destroy(surface: *mut c_void);
    fn cairo_surface_status(surface: *mut c_void) -> c_int;
    fn cairo_surface_flush(surface: *mut c_void);
    fn cairo_create(surface: *mut c_void) -> *mut c_void;
    fn cairo_destroy(cr: *mut c_void);
    fn cairo_status(cr: *mut c_void) -> c_int;
    fn cairo_save(cr: *mut c_void);
    fn cairo_restore(cr: *mut c_void);
    fn cairo_scale(cr: *mut c_void, x: c_double, y: c_double);
    fn cairo_translate(cr: *mut c_void, x: c_double, y: c_double);
    fn cairo_set_source_rgba(cr: *mut c_void, r: c_double, g: c_double, b: c_double, a: c_double);
    fn cairo_set_line_width(cr: *mut c_void, width: c_double);
    fn cairo_set_line_cap(cr: *mut c_void, style: c_int);
    fn cairo_set_line_join(cr: *mut c_void, style: c_int);
    fn cairo_move_to(cr: *mut c_void, x: c_double, y: c_double);
    fn cairo_line_to(cr: *mut c_void, x: c_double, y: c_double);
    fn cairo_rectangle(
        cr: *mut c_void,
        x: c_double,
        y: c_double,
        width: c_double,
        height: c_double,
    );
    fn cairo_arc(
        cr: *mut c_void,
        x: c_double,
        y: c_double,
        radius: c_double,
        start: c_double,
        end: c_double,
    );
    fn cairo_close_path(cr: *mut c_void);
    fn cairo_stroke(cr: *mut c_void);
    fn cairo_fill(cr: *mut c_void);
    fn cairo_clip(cr: *mut c_void);
}

#[link(name = "pangocairo-1.0")]
unsafe extern "C" {
    fn pango_cairo_create_layout(cr: *mut c_void) -> *mut c_void;
    fn pango_cairo_context_set_resolution(context: *mut c_void, dpi: c_double);
    fn pango_cairo_show_layout(cr: *mut c_void, layout: *mut c_void);
}

#[link(name = "pango-1.0")]
unsafe extern "C" {
    fn pango_layout_get_context(layout: *mut c_void) -> *mut c_void;
    fn pango_layout_set_markup(layout: *mut c_void, markup: *const c_char, length: c_int);
    fn pango_layout_set_width(layout: *mut c_void, width: c_int);
    fn pango_layout_set_height(layout: *mut c_void, height: c_int);
    fn pango_layout_set_alignment(layout: *mut c_void, alignment: c_int);
    fn pango_layout_set_wrap(layout: *mut c_void, wrap: c_int);
    fn pango_layout_get_pixel_size(layout: *mut c_void, width: *mut c_int, height: *mut c_int);
}

#[link(name = "gobject-2.0")]
unsafe extern "C" {
    fn g_object_unref(object: *mut c_void);
}

struct Canvas {
    surface: NonNull<c_void>,
    cr: NonNull<c_void>,
}

struct Layout(NonNull<c_void>);

impl Layout {
    fn new(cr: *mut c_void, markup: &str, width: f32, alignment: TextAlignment) -> Option<Self> {
        let markup = CString::new(markup).ok()?;
        // The caller keeps the Cairo context alive while the layout is in use.
        unsafe {
            let layout = NonNull::new(pango_cairo_create_layout(cr))?;
            // One text point covers one capture logical unit before Cairo applies output scale.
            pango_cairo_context_set_resolution(pango_layout_get_context(layout.as_ptr()), 72.0);
            pango_layout_set_markup(layout.as_ptr(), markup.as_ptr(), -1);
            pango_layout_set_width(layout.as_ptr(), (width * 1024.0) as i32);
            let alignment = match alignment {
                TextAlignment::Left => 0,
                TextAlignment::Center => 1,
                TextAlignment::Right => 2,
            };
            pango_layout_set_alignment(layout.as_ptr(), alignment);
            pango_layout_set_wrap(layout.as_ptr(), 2);
            Some(Self(layout))
        }
    }
}

impl Drop for Layout {
    fn drop(&mut self) {
        unsafe {
            g_object_unref(self.0.as_ptr());
        }
    }
}

impl Drop for Canvas {
    fn drop(&mut self) {
        // The context retains the surface while it is alive.
        unsafe {
            cairo_destroy(self.cr.as_ptr());
            cairo_surface_destroy(self.surface.as_ptr());
        }
    }
}

pub(crate) fn flatten(image: &mut RgbaImage, crop: Rect, marks: &[Mark]) -> Result<()> {
    if marks.is_empty() {
        return Ok(());
    }
    let (width, height) = image.dimensions();
    let layer = render(width, height, crop, marks, Some(image))?;
    for (original, overlay) in image.pixels_mut().zip(layer.pixels()) {
        if overlay[3] != 0 {
            original.blend(overlay);
        }
    }
    Ok(())
}

pub(crate) fn preview(crop: Rect, marks: &[Mark], sample: Option<&RgbaImage>) -> Option<RgbaImage> {
    if marks.is_empty() || crop.width < 1.0 || crop.height < 1.0 {
        return None;
    }
    let scale = (1280.0 / crop.width.max(crop.height)).min(1.0);
    let width = (crop.width * scale).ceil() as u32;
    let height = (crop.height * scale).ceil() as u32;
    render(width, height, crop, marks, sample).ok()
}

const TEXT_INSET: f32 = 4.0;

pub(crate) fn measure_text(mark: &Mark) -> Option<f32> {
    let width = (mark.rect().width - TEXT_INSET * 2.0).max(1.0);
    let label = if mark.label.is_empty() || mark.label.ends_with('\n') {
        format!("{} ", mark.label)
    } else {
        mark.label.clone()
    };
    let markup = text_markup(mark, &label);
    // Measuring wrapped text only needs a context, not a capture-sized pixel buffer.
    unsafe {
        let surface = NonNull::new(cairo_image_surface_create(0, 1, 1))?;
        let Some(cr) = NonNull::new(cairo_create(surface.as_ptr())) else {
            cairo_surface_destroy(surface.as_ptr());
            return None;
        };
        let canvas = Canvas { surface, cr };
        if cairo_status(canvas.cr.as_ptr()) != 0
            || cairo_surface_status(canvas.surface.as_ptr()) != 0
        {
            return None;
        }
        let layout = Layout::new(
            canvas.cr.as_ptr(),
            &markup,
            width,
            mark.text_style.alignment,
        )?;
        let mut height = 0;
        pango_layout_get_pixel_size(layout.0.as_ptr(), std::ptr::null_mut(), &mut height);
        Some(height as f32 + TEXT_INSET * 2.0 + 1.0)
    }
}

fn render(
    width: u32,
    height: u32,
    crop: Rect,
    marks: &[Mark],
    sample: Option<&RgbaImage>,
) -> Result<RgbaImage> {
    ensure!(
        width != 0 && height != 0 && crop.width > 0.0 && crop.height > 0.0,
        "Empty annotation canvas"
    );
    let pixels = u64::from(width) * u64::from(height);
    ensure!(
        pixels <= 64 * 1024 * 1024 && width <= i32::MAX as u32 / 4,
        "The annotation canvas is too large"
    );
    let mut bytes = vec![0_u8; pixels as usize * 4];
    ensure!(
        bytes.as_ptr().cast::<u32>().is_aligned(),
        "Unaligned annotation canvas"
    );
    // CAIRO_FORMAT_ARGB32 stores premultiplied channels in native-endian words.
    // Keep `bytes` pinned and untouched until the context and surface are destroyed.
    unsafe {
        let surface = NonNull::new(cairo_image_surface_create_for_data(
            bytes.as_mut_ptr(),
            0,
            width as i32,
            height as i32,
            (width * 4) as i32,
        ))
        .context("Could not allocate the annotation surface")?;
        let Some(cr) = NonNull::new(cairo_create(surface.as_ptr())) else {
            cairo_surface_destroy(surface.as_ptr());
            anyhow::bail!("Could not create the annotation context");
        };
        let canvas = Canvas { surface, cr };
        ensure!(
            cairo_status(cr.as_ptr()) == 0 && cairo_surface_status(surface.as_ptr()) == 0,
            "Could not initialize the annotation canvas"
        );
        cairo_scale(
            cr.as_ptr(),
            width as f64 / crop.width as f64,
            height as f64 / crop.height as f64,
        );
        cairo_set_line_cap(cr.as_ptr(), 1);
        cairo_set_line_join(cr.as_ptr(), 1);
        for mark in marks {
            paint(&canvas, mark, crop, sample);
        }
        cairo_surface_flush(surface.as_ptr());
        ensure!(
            cairo_status(cr.as_ptr()) == 0,
            "Could not render the annotations"
        );
        drop(canvas);
    }
    for pixel in bytes.chunks_exact_mut(4) {
        let value = u32::from_ne_bytes(pixel.try_into().unwrap());
        let [alpha, red, green, blue] = value.to_be_bytes();
        let unpremultiply = |channel| {
            if alpha == 0 {
                0
            } else {
                ((u16::from(channel) * 255 + u16::from(alpha) / 2) / u16::from(alpha)).min(255)
                    as u8
            }
        };
        pixel.copy_from_slice(&[
            unpremultiply(red),
            unpremultiply(green),
            unpremultiply(blue),
            alpha,
        ]);
    }
    RgbaImage::from_raw(width, height, bytes).context("Invalid annotation canvas dimensions")
}

fn paint(canvas: &Canvas, mark: &Mark, crop: Rect, sample: Option<&RgbaImage>) {
    let cr = canvas.cr.as_ptr();
    let rect = mark.rect();
    let width = if mark.tool == Tool::Highlight {
        13.0
    } else {
        2.6
    };
    let alpha = if mark.tool == Tool::Highlight {
        0.40
    } else {
        1.0
    };
    // `cr` stays valid for the paint operation and all dimensions are capture-local.
    unsafe {
        color(cr, mark.ink.rgb(), alpha);
        cairo_set_line_width(cr, width);
        match mark.tool {
            Tool::Select => (),
            Tool::Pen | Tool::Highlight => {
                move_to(cr, mark.start);
                if mark.stroke.is_empty() {
                    line_to(cr, Point::new(mark.start.x + 0.03, mark.start.y));
                } else {
                    for &point in &mark.stroke {
                        line_to(cr, point);
                    }
                }
                cairo_stroke(cr);
            }
            Tool::Rectangle if rect.width > 0.0 && rect.height > 0.0 => {
                rectangle(cr, rect);
                cairo_stroke(cr);
            }
            Tool::Ellipse if rect.width > 0.0 && rect.height > 0.0 => {
                cairo_save(cr);
                let center = rect.center();
                cairo_translate(cr, center.x.into(), center.y.into());
                cairo_scale(cr, (rect.width / 2.0).into(), (rect.height / 2.0).into());
                cairo_arc(cr, 0.0, 0.0, 1.0, 0.0, std::f64::consts::TAU);
                cairo_restore(cr);
                cairo_stroke(cr);
            }
            Tool::Arrow => {
                move_to(cr, mark.start);
                line_to(cr, mark.end);
                cairo_stroke(cr);
                if let Some([a, b]) = arrow_head(mark.start, mark.end, 11.0) {
                    move_to(cr, mark.end);
                    line_to(cr, a);
                    line_to(cr, b);
                    cairo_close_path(cr);
                    cairo_fill(cr);
                }
            }
            Tool::Counter => {
                let center = mark.start;
                if let Some([a, b]) = arrow_head(center, mark.end, 10.0)
                    && (mark.end.x - center.x).hypot(mark.end.y - center.y) > 15.0
                {
                    move_to(cr, mark.end);
                    line_to(cr, a);
                    line_to(cr, center);
                    line_to(cr, b);
                    cairo_close_path(cr);
                    cairo_fill(cr);
                }
                cairo_arc(
                    cr,
                    center.x.into(),
                    center.y.into(),
                    12.0,
                    0.0,
                    std::f64::consts::TAU,
                );
                cairo_fill(cr);
                let [r, g, b] = mark.ink.rgb();
                color(
                    cr,
                    if (u32::from(r) * 3 + u32::from(g) * 6 + u32::from(b)) > 1750 {
                        [0, 0, 0]
                    } else {
                        [255, 255, 255]
                    },
                    1.0,
                );
                let box_ = Rect::new(center.x - 13.0, center.y - 9.0, 26.0, 20.0);
                text(
                    cr,
                    box_,
                    &format!("<span font='Sans Bold 10'>{}</span>", escape(&mark.label)),
                    TextAlignment::Center,
                );
            }
            Tool::Mosaic => mosaic(cr, rect, crop, sample),
            Tool::Text => {
                let layout = Rect::new(
                    rect.x + TEXT_INSET,
                    rect.y + TEXT_INSET,
                    rect.width - TEXT_INSET * 2.0,
                    rect.height - TEXT_INSET * 2.0,
                );
                text(
                    cr,
                    layout,
                    &text_markup(mark, &mark.label),
                    mark.text_style.alignment,
                );
            }
            _ => (),
        }
    }
}

fn text_markup(mark: &Mark, label: &str) -> String {
    let style = mark.text_style;
    let label = escape(label);
    let size = (style.size * 1024.0).round() as i32;
    let weight = if style.bold { "bold" } else { "normal" };
    let slant = if style.italic { "italic" } else { "normal" };
    let underline = if style.underline { "single" } else { "none" };
    format!(
        "<span font_family='Sans' size='{size}' weight='{weight}' style='{slant}' underline='{underline}'>{label}</span>"
    )
}

unsafe fn text(cr: *mut c_void, bounds: Rect, markup: &str, alignment: TextAlignment) {
    if bounds.width <= 0.0 || bounds.height <= 0.0 {
        return;
    }
    let Some(layout) = Layout::new(cr, markup, bounds.width, alignment) else {
        return;
    };
    unsafe {
        pango_layout_set_height(layout.0.as_ptr(), (bounds.height * 1024.0) as i32);
        cairo_save(cr);
        rectangle(cr, bounds);
        cairo_clip(cr);
        move_to(cr, Point::new(bounds.x, bounds.y));
        pango_cairo_show_layout(cr, layout.0.as_ptr());
        cairo_restore(cr);
    }
}

unsafe fn mosaic(cr: *mut c_void, rect: Rect, crop: Rect, sample: Option<&RgbaImage>) {
    let Some(bounds) = rect.intersection(Rect::new(0.0, 0.0, crop.width, crop.height)) else {
        return;
    };
    let cell: f32 = 12.0;
    let mut x = bounds.x;
    while x < bounds.right() {
        let mut y = bounds.y;
        while y < bounds.bottom() {
            let tile = Rect::new(
                x,
                y,
                cell.min(bounds.right() - x),
                cell.min(bounds.bottom() - y),
            );
            let rgb = sample.map_or_else(
                || {
                    if (((x - bounds.x) / cell) as u32 + ((y - bounds.y) / cell) as u32)
                        .is_multiple_of(2)
                    {
                        [84, 88, 100]
                    } else {
                        [116, 120, 132]
                    }
                },
                |sample| tile_average(sample, crop, tile),
            );
            unsafe {
                color(cr, rgb, 1.0);
                rectangle(cr, tile);
                cairo_fill(cr);
            }
            y += cell;
        }
        x += cell;
    }
}

fn tile_average(sample: &RgbaImage, crop: Rect, tile: Rect) -> [u8; 3] {
    let scale_x = sample.width() as f32 / crop.width;
    let scale_y = sample.height() as f32 / crop.height;
    let x = (tile.x * scale_x) as u32;
    let y = (tile.y * scale_y) as u32;
    let right = ((tile.right() * scale_x).ceil() as u32).min(sample.width());
    let bottom = ((tile.bottom() * scale_y).ceil() as u32).min(sample.height());
    let mut sum = [0_u64; 3];
    let mut count = 0;
    for row in y..bottom {
        for col in x..right {
            let Rgba([r, g, b, _]) = *sample.get_pixel(col, row);
            sum[0] += u64::from(r);
            sum[1] += u64::from(g);
            sum[2] += u64::from(b);
            count += 1;
        }
    }
    sum.map(|channel| (channel / count.max(1)) as u8)
}

fn arrow_head(start: Point, end: Point, length: f32) -> Option<[Point; 2]> {
    let dx = end.x - start.x;
    let dy = end.y - start.y;
    let distance = dx.hypot(dy);
    if distance < 1.0 {
        return None;
    }
    let length = length.min(distance * 0.6);
    let (ux, uy) = (dx / distance, dy / distance);
    let x = end.x - ux * length;
    let y = end.y - uy * length;
    Some([
        Point::new(x - uy * length * 0.45, y + ux * length * 0.45),
        Point::new(x + uy * length * 0.45, y - ux * length * 0.45),
    ])
}

fn escape(text: &str) -> String {
    text.replace('\0', "�")
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

unsafe fn color(cr: *mut c_void, [r, g, b]: [u8; 3], alpha: f64) {
    unsafe {
        cairo_set_source_rgba(
            cr,
            f64::from(r) / 255.0,
            f64::from(g) / 255.0,
            f64::from(b) / 255.0,
            alpha,
        );
    }
}

unsafe fn rectangle(cr: *mut c_void, rect: Rect) {
    unsafe {
        cairo_rectangle(
            cr,
            rect.x.into(),
            rect.y.into(),
            rect.width.into(),
            rect.height.into(),
        );
    }
}

unsafe fn move_to(cr: *mut c_void, point: Point) {
    unsafe {
        cairo_move_to(cr, point.x.into(), point.y.into());
    }
}
unsafe fn line_to(cr: *mut c_void, point: Point) {
    unsafe {
        cairo_line_to(cr, point.x.into(), point.y.into());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Ink, TextStyle};

    fn text_mark(label: &str) -> Mark {
        Mark {
            tool: Tool::Text,
            ink: Ink::Red,
            start: Point::new(0.0, 0.0),
            end: Point::new(180.0, 100.0),
            stroke: Vec::new(),
            label: label.into(),
            text_style: TextStyle::default(),
        }
    }

    #[test]
    fn measured_height_preserves_multiline_text_through_export() {
        let single_height = measure_text(&text_mark("First line")).unwrap();
        let mut mark = text_mark("First line\nSecond line");
        let height = measure_text(&mark).unwrap();
        assert!(height > single_height);
        mark.end.y = height;
        let frame = Rect::new(0.0, 0.0, 180.0, 100.0);
        let mut image = RgbaImage::new(180, 100);
        flatten(&mut image, frame, &[mark]).unwrap();
        assert!(
            image
                .enumerate_pixels()
                .any(|(_, row, pixel)| row >= single_height as u32 && pixel[3] != 0)
        );
    }

    #[test]
    fn pen_includes_the_segment_from_button_down_to_first_motion() {
        let mark = Mark {
            tool: Tool::Pen,
            ink: Ink::Blue,
            start: Point::new(5.0, 12.0),
            end: Point::new(60.0, 12.0),
            stroke: vec![Point::new(40.0, 12.0), Point::new(60.0, 12.0)],
            label: String::new(),
            text_style: TextStyle::default(),
        };
        let frame = Rect::new(0.0, 0.0, 80.0, 40.0);
        let mut image = RgbaImage::new(80, 40);
        flatten(&mut image, frame, &[mark]).unwrap();
        assert_eq!(*image.get_pixel(20, 12), Rgba([31, 117, 250, 255]));
    }
}
