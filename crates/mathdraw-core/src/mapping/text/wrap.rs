//! Multi-line paragraph wrapping over single-run OpenType shaping.
//! Uses UAX #14 break opportunities (`unicode-linebreak`), TeX Liang English
//! hyphenation (`hypher`), and SMAWK global optimal ragged line breaking
//! (`textwrap::wrap_optimal_fit`).

use super::{FontInstance, GlyphRun, ShapingSpec, TextError, TextSpec, MAX_GLYPHS, MAX_TEXT_BYTES};
use hypher::{hyphenate, Lang};
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use textwrap::core::Fragment;
use textwrap::wrap_algorithms::{wrap_first_fit, wrap_optimal_fit, Penalties};
use unicode_linebreak::linebreaks;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum TextAlign {
    #[default]
    Left,
    Center,
    Right,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum WrapAlgorithm {
    /// SMAWK global optimal ragged fit via `textwrap::wrap_optimal_fit`.
    #[default]
    OptimalFit,
    /// Greedy first-fit fallback.
    FirstFit,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ParagraphSpec {
    /// Maximum target line width in PostScript points (finite, > 0).
    pub max_width_pt: f64,
    /// Horizontal alignment within the resolved block width.
    #[serde(default)]
    pub align: TextAlign,
    /// Multiplier applied to the font's natural line step `(ascent - descent + line_gap)` (finite, > 0).
    #[serde(default = "default_line_height_factor")]
    pub line_height_factor: f64,
    /// Extra vertical gap in pt inserted after collapsed blank lines (`\n\n+`) (finite, >= 0).
    #[serde(default)]
    pub paragraph_gap_pt: f64,
    /// Line-breaking strategy.
    #[serde(default)]
    pub algorithm: WrapAlgorithm,
    /// Enable TeX Liang hyphenation for ASCII Latin words (default: true).
    #[serde(default = "default_hyphenation")]
    pub hyphenation: bool,
}

fn default_line_height_factor() -> f64 {
    1.0
}

fn default_hyphenation() -> bool {
    true
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ParagraphMetrics {
    /// Actual maximum line advance width in pt (shrink-to-fit; may exceed `max_width_pt`
    /// only when a single unbreakable fragment exceeds `max_width_pt`).
    pub width_pt: f64,
    /// Total logical block height in pt (first line ascent to last line descent).
    pub height_pt: f64,
    /// Union ink bounding box `[xmin, ymin, xmax, ymax]` in block-local coordinates, if non-empty.
    pub ink: Option<[f64; 4]>,
    /// Baseline y-coordinate of the first line (relative to block bottom-left origin).
    pub first_baseline_y: f64,
    /// Baseline y-coordinate of the last line (relative to block bottom-left origin).
    pub last_baseline_y: f64,
    /// Number of shaped non-empty lines.
    pub line_count: usize,
}

#[derive(Debug, Clone)]
pub struct WrappedLine {
    /// Shaped single-line run (trailing whitespace trimmed; hyphen appended if soft-hyphenated).
    pub run: GlyphRun,
    /// Baseline anchor `[x, y]` in block-local PostScript points (y-up, bottom-left origin).
    pub origin: [f64; 2],
    /// UTF-8 byte range `[start, end)` in the `\r\n`-normalized input text.
    pub byte_range: [usize; 2],
}

#[derive(Debug, Clone)]
pub struct WrappedText {
    pub metrics: ParagraphMetrics,
    pub lines: Vec<WrappedLine>,
}

#[derive(Debug, Clone, Copy)]
enum HardBreak {
    None,
    Line,
    BlankLine,
}

#[derive(Debug, Clone, Copy)]
struct TextFragment {
    start: usize,
    core_end: usize,
    width: f64,
    ws_width: f64,
    penalty_width: f64,
    hyphenated: bool,
}

impl Fragment for TextFragment {
    fn width(&self) -> f64 {
        self.width
    }

    fn whitespace_width(&self) -> f64 {
        self.ws_width
    }

    fn penalty_width(&self) -> f64 {
        self.penalty_width
    }
}

fn empty_wrapped() -> WrappedText {
    WrappedText {
        metrics: ParagraphMetrics {
            width_pt: 0.0,
            height_pt: 0.0,
            ink: None,
            first_baseline_y: 0.0,
            last_baseline_y: 0.0,
            line_count: 0,
        },
        lines: Vec::new(),
    }
}

fn validate_paragraph(spec: &ParagraphSpec) -> Result<(), TextError> {
    if !spec.max_width_pt.is_finite() || spec.max_width_pt <= 0.0 {
        return Err(TextError::new("INVALID_WRAP_SPEC", "max_width_pt must be finite and positive"));
    }
    if !spec.line_height_factor.is_finite() || spec.line_height_factor <= 0.0 {
        return Err(TextError::new("INVALID_WRAP_SPEC", "line_height_factor must be finite and positive"));
    }
    if !spec.paragraph_gap_pt.is_finite() || spec.paragraph_gap_pt < 0.0 {
        return Err(TextError::new("INVALID_WRAP_SPEC", "paragraph_gap_pt must be finite and non-negative"));
    }
    Ok(())
}

fn normalize_and_validate_text(text: &str) -> Result<String, TextError> {
    if text.len() > MAX_TEXT_BYTES || text.chars().count() > MAX_GLYPHS {
        return Err(TextError::limit("UTF-8 input or scalar count"));
    }
    let normalized = text.replace("\r\n", "\n");
    if let Some((i, c)) =
        normalized.char_indices().find(|(_, c)| *c != '\n' && (c.is_control() || matches!(c, '\u{2028}' | '\u{2029}')))
    {
        return Err(TextError::new(
            "INVALID_TEXT",
            format!("control or line break at bytes {i}..{}", i + c.len_utf8()),
        ));
    }
    Ok(normalized)
}

/// Split normalized text into non-empty hard lines, collapsing one or more
/// consecutive blank/whitespace-only lines into a single `HardBreak::BlankLine`
/// (TeX-style blank-line collapsing), and ignoring leading/trailing blank lines.
fn split_hard_lines(normalized: &str) -> Vec<(usize, &str, HardBreak)> {
    let mut out = Vec::new();
    let mut pos = 0usize;
    let mut blank_seen = false;
    for raw in normalized.split('\n') {
        let start = pos;
        pos += raw.len() + 1;
        if raw.trim().is_empty() {
            blank_seen |= !out.is_empty();
            continue;
        }
        let gap = match (out.is_empty(), blank_seen) {
            (true, _) => HardBreak::None,
            (false, true) => HardBreak::BlankLine,
            (false, false) => HardBreak::Line,
        };
        blank_seen = false;
        out.push((start, raw, gap));
    }
    out
}

fn advance_in_range(shaped: &GlyphRun, start: usize, end: usize) -> f64 {
    let mut total = 0.0_f64;
    for g in &shaped.items {
        if let Some([c_start, _]) = g.cluster {
            if c_start >= start && c_start < end {
                total += g.advance[0];
            }
        }
    }
    total.max(0.0)
}

/// Locate the inner contiguous ASCII alphabetic word inside a segment core,
/// stripping leading/trailing punctuation, if it is at least 5 bytes long.
fn inner_latin_word(core: &str) -> Option<(usize, usize)> {
    let bytes = core.as_bytes();
    let a = bytes.iter().position(|b| b.is_ascii_alphabetic())?;
    let b = bytes.iter().rposition(|b| b.is_ascii_alphabetic())? + 1;
    if b - a < 5 || !bytes[a..b].iter().all(|c| c.is_ascii_alphabetic()) {
        return None;
    }
    Some((a, b))
}

fn push_segment_fragments(
    out: &mut Vec<TextFragment>,
    raw: &str,
    shaped: &GlyphRun,
    seg_start: usize,
    seg_end: usize,
    hyphen_pt: Option<f64>,
) {
    let core = raw[seg_start..seg_end].trim_end_matches(char::is_whitespace);
    let core_end = seg_start + core.len();
    let ws_width = advance_in_range(shaped, core_end, seg_end);

    let Some(h_pt) = hyphen_pt else {
        let width = advance_in_range(shaped, seg_start, core_end);
        out.push(TextFragment { start: seg_start, core_end, width, ws_width, penalty_width: 0.0, hyphenated: false });
        return;
    };

    let Some((a, b)) = inner_latin_word(core) else {
        let width = advance_in_range(shaped, seg_start, core_end);
        out.push(TextFragment { start: seg_start, core_end, width, ws_width, penalty_width: 0.0, hyphenated: false });
        return;
    };

    let syllables: Vec<&str> = hyphenate(&core[a..b], Lang::English).collect();
    if syllables.len() <= 1 {
        let width = advance_in_range(shaped, seg_start, core_end);
        out.push(TextFragment { start: seg_start, core_end, width, ws_width, penalty_width: 0.0, hyphenated: false });
        return;
    }

    let mut cur_start = seg_start;
    let mut syl_pos = seg_start + a;
    for (idx, syl) in syllables.iter().enumerate() {
        let is_last = idx + 1 == syllables.len();
        syl_pos += syl.len();
        let cur_end = if is_last { core_end } else { syl_pos };
        let width = advance_in_range(shaped, cur_start, cur_end);
        out.push(TextFragment {
            start: cur_start,
            core_end: cur_end,
            width,
            ws_width: if is_last { ws_width } else { 0.0 },
            penalty_width: if is_last { 0.0 } else { h_pt },
            hyphenated: !is_last,
        });
        cur_start = cur_end;
    }
}

fn build_fragments(raw: &str, shaped: &GlyphRun, hyphen_pt: Option<f64>) -> Vec<TextFragment> {
    let mut fragments = Vec::new();
    let mut seg_start = 0usize;
    for (seg_end, _) in linebreaks(raw) {
        if seg_end > seg_start {
            push_segment_fragments(&mut fragments, raw, shaped, seg_start, seg_end, hyphen_pt);
            seg_start = seg_end;
        }
    }
    fragments
}

fn scaled_line_width(slice: &[TextFragment]) -> f64 {
    let Some((last, init)) = slice.split_last() else { return 0.0 };
    let init_w: f64 = init.iter().map(|f| f.width + f.ws_width).sum();
    init_w + last.width + last.penalty_width
}

fn has_breakable_overflow(lines: &[&[TextFragment]], limit: f64) -> bool {
    lines.iter().any(|line| line.len() > 1 && scaled_line_width(line) > limit)
}

type ShapedLine = (GlyphRun, [usize; 2]);

fn shape_slice(
    font: &Arc<FontInstance>,
    shaping: &ShapingSpec,
    size_pt: f64,
    raw: &str,
    slice: &[TextFragment],
) -> Result<Option<ShapedLine>, TextError> {
    let (Some(first), Some(last)) = (slice.first(), slice.last()) else { return Ok(None) };
    let (s, e) = (first.start, last.core_end);
    if e <= s {
        return Ok(None);
    }
    let run = if last.hyphenated {
        let mut text = String::with_capacity(e - s + 1);
        text.push_str(&raw[s..e]);
        text.push('-');
        font.shape(shaping, size_pt, &text)?
    } else {
        font.shape(shaping, size_pt, &raw[s..e])?
    };
    Ok(Some((run, [s, e])))
}

fn fit_prefix(
    font: &Arc<FontInstance>,
    shaping: &ShapingSpec,
    size_pt: f64,
    raw: &str,
    pt_limit: f64,
    slice: &[TextFragment],
) -> Result<(Option<ShapedLine>, usize), TextError> {
    for split_at in (2..=slice.len()).rev() {
        let Some((run, range)) = shape_slice(font, shaping, size_pt, raw, &slice[..split_at])? else { continue };
        if run.metrics.advance[0] <= pt_limit {
            return Ok((Some((run, range)), split_at));
        }
    }
    Ok((shape_slice(font, shaping, size_pt, raw, &slice[..1])?, 1))
}

fn shape_verified_lines(
    font: &Arc<FontInstance>,
    shaping: &ShapingSpec,
    size_pt: f64,
    raw: &str,
    base_offset: usize,
    pt_limit: f64,
    slices: Vec<&[TextFragment]>,
) -> Result<Vec<ShapedLine>, TextError> {
    let mut runs = Vec::with_capacity(slices.len());
    let mut queue: std::collections::VecDeque<&[TextFragment]> = slices.into();
    while let Some(slice) = queue.pop_front() {
        if slice.is_empty() {
            continue;
        }
        let (shaped, used) = fit_prefix(font, shaping, size_pt, raw, pt_limit, slice)?;
        if let Some((run, [s, e])) = shaped {
            runs.push((run, [base_offset + s, base_offset + e]));
        }
        if used < slice.len() {
            queue.push_front(&slice[used..]);
        }
    }
    Ok(runs)
}

fn wrap_hard_line(
    font: &Arc<FontInstance>,
    shaping: &ShapingSpec,
    size_pt: f64,
    paragraph: &ParagraphSpec,
    hyphen_pt: Option<f64>,
    base_offset: usize,
    raw: &str,
) -> Result<Vec<ShapedLine>, TextError> {
    let full = font.shape(shaping, size_pt, raw)?;
    let fragments = build_fragments(raw, &full, hyphen_pt);
    if fragments.is_empty() {
        return Ok(Vec::new());
    }

    // Normalize widths to approximate character units (~0.5 em) so textwrap's quadratic
    // penalties remain scale-invariant across arbitrary font sizes.
    let unit = size_pt * 0.5;
    let scaled: Vec<TextFragment> = fragments
        .iter()
        .map(|f| TextFragment {
            width: f.width / unit,
            ws_width: f.ws_width / unit,
            penalty_width: f.penalty_width / unit,
            ..*f
        })
        .collect();
    let scaled_base = paragraph.max_width_pt / unit;
    let scaled_limit = scaled_base + f64::EPSILON * 64.0 * scaled_base.max(1.0);
    let pt_limit = paragraph.max_width_pt + f64::EPSILON * 64.0 * paragraph.max_width_pt.max(1.0);

    let wrapped_slices: Vec<&[TextFragment]> = match paragraph.algorithm {
        WrapAlgorithm::OptimalFit => {
            let penalties = Penalties::new();
            match wrap_optimal_fit(&scaled, &[scaled_limit], &penalties) {
                Ok(lines) if !has_breakable_overflow(&lines, scaled_limit) => lines,
                _ => wrap_first_fit(&scaled, &[scaled_limit]),
            }
        }
        WrapAlgorithm::FirstFit => wrap_first_fit(&scaled, &[scaled_limit]),
    };

    if wrapped_slices.len() == 1 {
        let only = wrapped_slices[0];
        let full_span = only.first().is_some_and(|f| f.start == 0)
            && only.last().is_some_and(|l| l.core_end == raw.len() && !l.hyphenated);
        if full_span && (only.len() == 1 || full.metrics.advance[0] <= pt_limit) {
            return Ok(vec![(full, [base_offset, base_offset + raw.len()])]);
        }
    }

    shape_verified_lines(font, shaping, size_pt, raw, base_offset, pt_limit, wrapped_slices)
}

fn union_ink(acc: Option<[f64; 4]>, line_ink: Option<[f64; 4]>, ox: f64, oy: f64) -> Option<[f64; 4]> {
    let [x0, y0, x1, y1] = line_ink?;
    let shifted = [x0 + ox, y0 + oy, x1 + ox, y1 + oy];
    Some(match acc {
        None => shifted,
        Some([a0, b0, a1, b1]) => [a0.min(shifted[0]), b0.min(shifted[1]), a1.max(shifted[2]), b1.max(shifted[3])],
    })
}

fn layout_runs(
    raw_runs: Vec<(GlyphRun, [usize; 2], HardBreak)>,
    size_pt: f64,
    paragraph: &ParagraphSpec,
) -> WrappedText {
    if raw_runs.is_empty() {
        return empty_wrapped();
    }
    let first_m = raw_runs[0].0.metrics;
    let natural = first_m.ascent - first_m.descent + first_m.line_gap;
    let line_step = if natural.is_finite() && natural > 0.0 { natural } else { size_pt } * paragraph.line_height_factor;

    let mut prelim_y = Vec::with_capacity(raw_runs.len());
    let mut y = 0.0_f64;
    for (idx, (_, _, gap)) in raw_runs.iter().enumerate() {
        if idx > 0 {
            y -= match gap {
                HardBreak::None | HardBreak::Line => line_step,
                HardBreak::BlankLine => line_step + paragraph.paragraph_gap_pt,
            };
        }
        prelim_y.push(y);
    }

    let bottom = *prelim_y.last().unwrap() + raw_runs.last().unwrap().0.metrics.descent;
    let height_pt = (prelim_y[0] + first_m.ascent - bottom).max(0.0);
    let width_pt = raw_runs.iter().map(|(r, _, _)| r.metrics.advance[0].max(0.0)).fold(0.0_f64, f64::max);

    let mut ink = None;
    let mut lines = Vec::with_capacity(raw_runs.len());
    for ((run, byte_range, _), py) in raw_runs.into_iter().zip(prelim_y) {
        let adv = run.metrics.advance[0].max(0.0);
        let ox = match paragraph.align {
            TextAlign::Left => 0.0,
            TextAlign::Center => (width_pt - adv) * 0.5,
            TextAlign::Right => width_pt - adv,
        };
        let oy = py - bottom;
        ink = union_ink(ink, run.metrics.ink, ox, oy);
        lines.push(WrappedLine { run, origin: [ox, oy], byte_range });
    }

    let metrics = ParagraphMetrics {
        width_pt,
        height_pt,
        ink,
        first_baseline_y: lines[0].origin[1],
        last_baseline_y: lines.last().unwrap().origin[1],
        line_count: lines.len(),
    };
    WrappedText { metrics, lines }
}

impl FontInstance {
    pub fn wrap(
        self: &Arc<Self>,
        shaping: &ShapingSpec,
        size_pt: f64,
        paragraph: &ParagraphSpec,
        text: &str,
    ) -> Result<WrappedText, TextError> {
        self.wrap_inner(shaping, size_pt, paragraph, text).map_err(|e| e.context(self, "wrapText"))
    }

    fn wrap_inner(
        self: &Arc<Self>,
        shaping: &ShapingSpec,
        size_pt: f64,
        paragraph: &ParagraphSpec,
        text: &str,
    ) -> Result<WrappedText, TextError> {
        validate_paragraph(paragraph)?;
        let normalized = normalize_and_validate_text(text)?;
        let hard_lines = split_hard_lines(&normalized);
        if hard_lines.is_empty() {
            let _ = self.shape(shaping, size_pt, "")?;
            return Ok(empty_wrapped());
        }

        let hyphen_pt = if paragraph.hyphenation {
            self.shape(shaping, size_pt, "-").ok().map(|r| r.metrics.advance[0].max(0.0))
        } else {
            None
        };

        let mut raw_runs = Vec::new();
        for (base_offset, raw, gap_before) in hard_lines {
            let wrapped = wrap_hard_line(self, shaping, size_pt, paragraph, hyphen_pt, base_offset, raw)?;
            for (idx, (run, range)) in wrapped.into_iter().enumerate() {
                let gap = if idx == 0 { gap_before } else { HardBreak::Line };
                raw_runs.push((run, range, gap));
            }
        }
        Ok(layout_runs(raw_runs, size_pt, paragraph))
    }
}

pub fn wrap_text(spec: &TextSpec, paragraph: &ParagraphSpec, text: &str) -> Result<WrappedText, TextError> {
    Arc::new(FontInstance::load(&spec.font)?).wrap(&spec.shaping, spec.size_pt, paragraph, text)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mapping::text::FontSpec;

    fn default_text_spec(size_pt: f64) -> TextSpec {
        TextSpec { font: FontSpec::default(), shaping: ShapingSpec::default(), size_pt }
    }

    fn default_para(max_width_pt: f64) -> ParagraphSpec {
        ParagraphSpec {
            max_width_pt,
            align: TextAlign::Left,
            line_height_factor: 1.0,
            paragraph_gap_pt: 0.0,
            algorithm: WrapAlgorithm::OptimalFit,
            hyphenation: true,
        }
    }

    #[test]
    fn single_line_shrinks_to_fit() {
        let wrapped = wrap_text(&default_text_spec(12.0), &default_para(300.0), "Hello").unwrap();
        assert_eq!(wrapped.metrics.line_count, 1);
        assert!(wrapped.metrics.width_pt > 0.0 && wrapped.metrics.width_pt < 100.0);
        assert!((wrapped.metrics.first_baseline_y - wrapped.metrics.last_baseline_y).abs() < 1e-9);
        assert_eq!(wrapped.lines[0].origin[0], 0.0);
    }

    #[test]
    fn hyphenates_long_english_words_when_enabled() {
        let text = "Differential geometry studies extraordinary Riemannian parameterizations.";
        let on = wrap_text(&default_text_spec(10.0), &default_para(90.0), text).unwrap();
        assert!(on.lines.iter().any(|l| l.run.text.as_deref().is_some_and(|s| s.ends_with('-'))));
        let mut off_para = default_para(90.0);
        off_para.hyphenation = false;
        let off = wrap_text(&default_text_spec(10.0), &off_para, text).unwrap();
        assert!(off.lines.iter().all(|l| !l.run.text.as_deref().is_some_and(|s| s.ends_with('-'))));
    }

    #[test]
    fn tex_style_blank_line_collapsing() {
        let spec = default_text_spec(12.0);
        let mut para = default_para(300.0);
        para.paragraph_gap_pt = 6.0;
        let two_newlines = wrap_text(&spec, &para, "First\n\nSecond").unwrap();
        let four_newlines = wrap_text(&spec, &para, "\n\nFirst\n\n   \n\nSecond\n\n").unwrap();
        assert_eq!(two_newlines.metrics.line_count, 2);
        assert_eq!(four_newlines.metrics.line_count, 2);
        assert!((two_newlines.metrics.height_pt - four_newlines.metrics.height_pt).abs() < 1e-9);
        let single_nl = wrap_text(&spec, &para, "First\nSecond").unwrap();
        let step_single = single_nl.lines[0].origin[1] - single_nl.lines[1].origin[1];
        let step_blank = two_newlines.lines[0].origin[1] - two_newlines.lines[1].origin[1];
        assert!((step_blank - (step_single + 6.0)).abs() < 1e-6);
    }

    #[test]
    fn center_and_right_alignment_trim_trailing_whitespace() {
        let spec = default_text_spec(12.0);
        let mut para = default_para(300.0);
        para.align = TextAlign::Right;
        let wrapped = wrap_text(&spec, &para, "Longer top line\nHi   ").unwrap();
        assert_eq!(wrapped.metrics.line_count, 2);
        let line0_right = wrapped.lines[0].origin[0] + wrapped.lines[0].run.metrics.advance[0];
        let line1_right = wrapped.lines[1].origin[0] + wrapped.lines[1].run.metrics.advance[0];
        assert!((line0_right - line1_right).abs() < 1e-6);
        assert_eq!(wrapped.lines[1].run.text.as_deref(), Some("Hi"));
    }

    #[test]
    fn rejects_invalid_wrap_spec_and_control_chars() {
        let spec = default_text_spec(12.0);
        let mut bad = default_para(0.0);
        assert_eq!(wrap_text(&spec, &bad, "Hello").unwrap_err().code, "INVALID_WRAP_SPEC");
        bad.max_width_pt = 100.0;
        bad.line_height_factor = -1.0;
        assert_eq!(wrap_text(&spec, &bad, "Hello").unwrap_err().code, "INVALID_WRAP_SPEC");
        assert_eq!(wrap_text(&spec, &default_para(100.0), "a\tb").unwrap_err().code, "INVALID_TEXT");
    }

    #[test]
    fn empty_and_whitespace_only_input_returns_zero_lines() {
        let wrapped = wrap_text(&default_text_spec(12.0), &default_para(100.0), "   \n\n  ").unwrap();
        assert_eq!(wrapped.metrics.line_count, 0);
        assert_eq!(wrapped.metrics.width_pt, 0.0);
        assert_eq!(wrapped.metrics.height_pt, 0.0);
        assert!(wrapped.lines.is_empty());
    }

    #[test]
    fn wrap_v15_breakable_pair_respects_max_width() {
        let spec = default_text_spec(10.0);
        let whole = wrap_text(&spec, &default_para(100.0), "a b").unwrap();
        let limit = whole.metrics.width_pt - 0.1;
        for algorithm in [WrapAlgorithm::FirstFit, WrapAlgorithm::OptimalFit] {
            let mut para = default_para(limit);
            para.algorithm = algorithm;
            para.hyphenation = false;
            let out = wrap_text(&spec, &para, "a b").unwrap();
            assert!(out.metrics.width_pt <= limit + 1e-9, "{algorithm:?} {:?}", out.metrics);
            assert_eq!(out.lines.len(), 2);
            assert_eq!(out.lines[0].byte_range, [0, 1]);
            assert_eq!(out.lines[1].byte_range, [2, 3]);
        }
    }

    #[test]
    fn wrap_v15_indivisible_word_retains_actual_advance() {
        let spec = default_text_spec(10.0);
        let whole = wrap_text(&spec, &default_para(100.0), "word").unwrap();
        for algorithm in [WrapAlgorithm::FirstFit, WrapAlgorithm::OptimalFit] {
            let mut para = default_para(whole.metrics.width_pt * 0.5);
            para.algorithm = algorithm;
            para.hyphenation = false;
            let out = wrap_text(&spec, &para, "word").unwrap();
            assert_eq!(out.lines.len(), 1);
            assert_eq!(out.lines[0].byte_range, [0, 4]);
            assert!((out.metrics.width_pt - whole.metrics.width_pt).abs() < 1e-9);
        }
    }

    fn assert_scaled_wrap(text: &str, algorithm: WrapAlgorithm, hyphenation: bool) {
        let mut para = default_para(126.0);
        para.algorithm = algorithm;
        para.hyphenation = hyphenation;
        let base = wrap_text(&default_text_spec(8.8), &para, text).unwrap();
        assert!(base.lines.len() > 1);
        for k in [0.5, 1.25, 1.5, 2.0, 4.0] {
            para.max_width_pt = 126.0 * k;
            let out = wrap_text(&default_text_spec(8.8 * k), &para, text).unwrap();
            assert_eq!(base.lines.len(), out.lines.len(), "{algorithm:?} {hyphenation} {k}");
            for (a, b) in base.lines.iter().zip(&out.lines) {
                assert_eq!(a.byte_range, b.byte_range, "{algorithm:?} {hyphenation} {k}");
                assert_eq!(a.run.text.as_deref(), b.run.text.as_deref());
                assert!((a.run.metrics.advance[0] - b.run.metrics.advance[0] / k).abs() < 1e-8);
            }
        }
    }

    #[test]
    fn wrap_v15_scale_preserves_breaks_and_widths() {
        let text = "Differential geometry investigates extraordinary Riemannian parameterizations and characteristic decompositions.";
        for (algorithm, hyphenation) in [
            (WrapAlgorithm::FirstFit, false),
            (WrapAlgorithm::FirstFit, true),
            (WrapAlgorithm::OptimalFit, false),
            (WrapAlgorithm::OptimalFit, true),
        ] {
            assert_scaled_wrap(text, algorithm, hyphenation);
        }
    }

    #[test]
    fn wrap_v15_first_fit_exact_width_survives_decimal_scaling() {
        let whole = wrap_text(&default_text_spec(10.0), &default_para(100.0), "a b").unwrap();
        for k in [1.0, 0.88, 2.0, 4.0] {
            let mut para = default_para(whole.metrics.width_pt * k);
            para.hyphenation = false;
            para.algorithm = WrapAlgorithm::FirstFit;
            let out = wrap_text(&default_text_spec(10.0 * k), &para, "a b").unwrap();
            assert_eq!(out.lines.len(), 1, "exact fit at scale {k}");
            assert_eq!(out.lines[0].byte_range, [0, 3]);
        }
    }
}
